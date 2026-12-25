"""Testes unitários de migrações SQLite, invariantes §7 e repositórios."""

import hashlib
import shutil
import sqlite3
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database
from packages.storage.repositories import (
    LensRepository,
    NoteRepository,
    SessionRepository,
    SettingsRepository,
    SourceRepository,
)


def _make_db(tmp_path: Path) -> Database:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()
    return db


def test_migrations_from_scratch_and_idempotency(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.sqlite")
    applied_first = db.migrate()
    assert applied_first == ["0001_initial.sql", "0002_indexes_and_triggers.sql"]
    assert db.integrity_check() is True

    applied_second = db.migrate()
    assert applied_second == []

    versions = [m["version"] for m in db.applied_migrations()]
    assert versions == ["0001_initial.sql", "0002_indexes_and_triggers.sql"]

    expected_tables = {
        "sources",
        "media_assets",
        "transcripts",
        "segments",
        "chunks",
        "chunk_segments",
        "lenses",
        "runs",
        "insights",
        "evidence",
        "jobs",
        "embeddings",
        "qna_sessions",
        "qna_messages",
        "user_notes",
        "exports",
        "integration_events",
        "auth_sessions",
        "pairing_codes",
        "app_settings",
        "schema_migrations",
        "search_fts",
    }
    with db.connect() as conn:
        journal = conn.execute("PRAGMA journal_mode").fetchone()[0]
        assert str(journal).lower() == "wal"
        fk_enabled = conn.execute("PRAGMA foreign_keys").fetchone()[0]
        assert fk_enabled == 1
        rows = conn.execute(
            "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"
        ).fetchall()
        found = {r["name"] for r in rows}

    assert expected_tables.issubset(found)


def test_migration_checksum_tamper_detected(tmp_path: Path) -> None:
    mig_dir = tmp_path / "migrations"
    src_mig_dir = Path("packages/storage/migrations").resolve()
    shutil.copytree(src_mig_dir, mig_dir)

    db = Database(tmp_path / "destilador.sqlite", migrations_dir=mig_dir)
    db.migrate()

    target_sql = mig_dir / "0002_indexes_and_triggers.sql"
    target_sql.write_text(
        target_sql.read_text(encoding="utf-8") + "\n-- adulterado\n",
        encoding="utf-8",
    )

    with pytest.raises(DestiladorError) as exc_info:
        db.migrate()
    assert exc_info.value.code == ErrorCode.CONFLICT
    assert exc_info.value.status_code == 409


def test_seed_default_lenses_and_custom_version(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    repo = LensRepository(db)

    lenses = repo.list_lenses()
    keys = {lens["key"] for lens in lenses}
    assert keys == {"technical", "practical", "knowledge", "critical", "opportunity"}

    # Re-execução é idempotente
    assert repo.seed_default_lenses() == 0

    custom = repo.create_custom_lens(
        key="architecture",
        title="Arquitetura",
        description="Decisões arquiteturais",
        prompt="Extraia ADRs e trade-offs.",
    )
    assert custom["version"] == 1
    custom_v2 = repo.create_custom_lens(
        key="architecture",
        title="Arquitetura v2",
        description="Decisões arquiteturais v2",
        prompt="Extraia ADRs, trade-offs e riscos.",
    )
    assert custom_v2["version"] == 2


def test_evidence_rejects_segment_from_other_transcript(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    sources = SourceRepository(db)
    s1 = sources.create_source(kind="upload", title="Fonte 1", permission_basis="owner")
    s2 = sources.create_source(kind="upload", title="Fonte 2", permission_basis="owner")
    now = utc_now_iso()

    t1, t2 = new_uuid(), new_uuid()
    seg1, seg2 = new_uuid(), new_uuid()
    run1, ins1 = new_uuid(), new_uuid()

    with db.connect() as conn:
        lens_id = conn.execute("SELECT id FROM lenses WHERE key = 'technical'").fetchone()["id"]
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'asr', 'pt-BR', 'h1', ?)",
            (t1, s1["id"], now),
        )
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'asr', 'pt-BR', 'h2', ?)",
            (t2, s2["id"], now),
        )
        conn.execute(
            "INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text) "
            "VALUES (?, ?, 0, 0, 1000, 'Trecho 1')",
            (seg1, t1),
        )
        conn.execute(
            "INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text) "
            "VALUES (?, ?, 0, 0, 1000, 'Trecho 2')",
            (seg2, t2),
        )
        conn.execute(
            "INSERT INTO runs ("
            "id, source_id, transcript_id, lens_id, lens_version, provider, model, "
            "prompt_hash, status, created_at"
            ") VALUES (?, ?, ?, ?, 1, 'mock', 'mock-1', 'ph', 'succeeded', ?)",
            (run1, s1["id"], t1, lens_id, now),
        )
        conn.execute(
            "INSERT INTO insights "
            "(id, run_id, title, claim, kind, support_kind, relevance, status, created_at) "
            "VALUES (?, ?, 'Insight', 'Claim', 'technique', 'direct', 2, 'valid', ?)",
            (ins1, run1, now),
        )
        # Evidência válida da mesma transcrição funciona
        conn.execute(
            "INSERT INTO evidence (insight_id, segment_id, quote, position) "
            "VALUES (?, ?, 'Trecho 1', 0)",
            (ins1, seg1),
        )

    # Evidência apontando para segmento de outra transcrição deve falhar no trigger
    with pytest.raises(sqlite3.IntegrityError, match="evidence segment transcript mismatch"):
        with db.connect() as conn:
            conn.execute(
                "INSERT INTO evidence (insight_id, segment_id, quote, position) "
                "VALUES (?, ?, 'Trecho 2', 1)",
                (ins1, seg2),
            )


def test_foreign_keys_and_check_constraints(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    with pytest.raises(sqlite3.IntegrityError):
        with db.connect() as conn:
            conn.execute(
                "INSERT INTO transcripts "
                "(id, source_id, method, language, content_hash, created_at) "
                "VALUES (?, 'inexistente', 'asr', 'pt-BR', 'h', ?)",
                (new_uuid(), utc_now_iso()),
            )

    sources = SourceRepository(db)
    s1 = sources.create_source(kind="upload", title="S1", permission_basis="owner")
    tid = new_uuid()
    with db.connect() as conn:
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'asr', 'pt-BR', 'h', ?)",
            (tid, s1["id"], utc_now_iso()),
        )

    # end_ms <= start_ms deve falhar
    with pytest.raises(sqlite3.IntegrityError):
        with db.connect() as conn:
            conn.execute(
                "INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text) "
                "VALUES (?, ?, 0, 500, 500, 'invalido')",
                (new_uuid(), tid),
            )


def test_sessions_and_pairing_codes(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    repo = SessionRepository(db)

    session = repo.create_session(label="desktop-local", ttl_seconds=60)
    token = session["token"]

    # Token em claro nunca é persistido no banco
    with db.connect() as conn:
        row = conn.execute(
            "SELECT token_hash FROM auth_sessions WHERE id = ?", (session["id"],)
        ).fetchone()
        assert row["token_hash"] == hashlib.sha256(token.encode("utf-8")).hexdigest()
        assert row["token_hash"] != token

    assert repo.verify_token(token) is not None
    assert repo.revoke_session(session["id"]) is True
    assert repo.verify_token(token) is None

    # Sessão expirada
    expired = repo.create_session(label="expired-dev", ttl_seconds=-10)
    assert repo.verify_token(expired["token"]) is None

    # Pareamento válido é uso único
    pairing = repo.create_pairing_code(ttl_seconds=60)
    exchanged = repo.exchange_pairing_code(pairing["code"], "android-pixel")
    assert exchanged is not None
    assert repo.verify_token(exchanged["token"]) is not None
    assert repo.exchange_pairing_code(pairing["code"], "android-dup") is None

    # Pareamento expirado é rejeitado
    expired_pairing = repo.create_pairing_code(ttl_seconds=60)
    past_iso = (datetime.now(UTC) - timedelta(seconds=10)).isoformat().replace("+00:00", "Z")
    with db.connect() as conn:
        conn.execute(
            "UPDATE pairing_codes SET expires_at = ? WHERE code_hash = ?",
            (past_iso, hashlib.sha256(expired_pairing["code"].encode("utf-8")).hexdigest()),
        )
    assert repo.exchange_pairing_code(expired_pairing["code"], "android-late") is None


def test_settings_reject_secret_keys_and_notes_crud(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    settings_repo = SettingsRepository(db)

    updated = settings_repo.patch_settings({"asr_model": "medium", "max_duration_minutes": 120})
    assert updated["asr_model"] == "medium"
    assert updated["max_duration_minutes"] == 120

    for bad_key in ("api_key", "token", "secret", "password", "openai_api_key"):
        with pytest.raises(DestiladorError) as exc_info:
            settings_repo.patch_settings({bad_key: "valor-proibido"})
        assert exc_info.value.code == ErrorCode.VALIDATION_ERROR

    sources = SourceRepository(db)
    notes = NoteRepository(db)
    src = sources.create_source(kind="upload", title="Aula SQLite", permission_basis="owner")
    note = notes.create_note(src["id"], "Rever PRAGMA WAL.")
    assert len(notes.list_notes(src["id"])) == 1
    assert notes.delete_note(note["id"]) is True
    assert notes.list_notes(src["id"]) == []

    # Soft delete remove do FTS5 e oculta da consulta padrão
    assert sources.soft_delete_source(src["id"]) is True
    assert sources.get_source(src["id"]) is None
    assert sources.get_source(src["id"], include_deleted=True) is not None
    with db.connect() as conn:
        fts_count = conn.execute(
            "SELECT COUNT(*) FROM search_fts WHERE source_id = ?", (src["id"],)
        ).fetchone()[0]
    assert fts_count == 0
