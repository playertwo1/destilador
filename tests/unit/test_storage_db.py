"""Testes unitários de migrações SQLite, invariantes §7 e repositórios."""

import hashlib
import shutil
import sqlite3
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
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
    assert applied_first == [
        "0001_initial.sql",
        "0002_indexes_and_triggers.sql",
        "0003_transcript_highlights.sql",
        "0004_collections_and_tags.sql",
        "0005_job_indexes.sql",
        "0006_sources_lookup_indexes.sql",
        "0007_embeddings_binary_index.sql",
        "0008_job_asr_windows.sql",
        "0009_export_sources.sql",
        "0010_highlight_review_state.sql",
        "0011_document_extract_method.sql",
        "0012_sources_unique_active_indexes.sql",
        "0013_highlight_query_indexes.sql",
        "0014_embeddings_source_id.sql",
    ]
    assert db.integrity_check() is True

    applied_second = db.migrate()
    assert applied_second == []

    versions = [m["version"] for m in db.applied_migrations()]
    assert versions == [
        "0001_initial.sql",
        "0002_indexes_and_triggers.sql",
        "0003_transcript_highlights.sql",
        "0004_collections_and_tags.sql",
        "0005_job_indexes.sql",
        "0006_sources_lookup_indexes.sql",
        "0007_embeddings_binary_index.sql",
        "0008_job_asr_windows.sql",
        "0009_export_sources.sql",
        "0010_highlight_review_state.sql",
        "0011_document_extract_method.sql",
        "0012_sources_unique_active_indexes.sql",
        "0013_highlight_query_indexes.sql",
        "0014_embeddings_source_id.sql",
    ]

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
        "transcript_highlights",
        "collections",
        "collection_sources",
        "tags",
        "source_tags",
        "exports",
        "export_sources",
        "job_asr_windows",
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
    assert custom["is_custom"] is True
    custom_v2 = repo.create_custom_lens(
        key="architecture",
        title="Arquitetura v2",
        description="Decisões arquiteturais v2",
        prompt="Extraia ADRs, trade-offs e riscos.",
    )
    assert custom_v2["version"] == 2
    assert custom_v2["is_custom"] is True

    active_arch = [lens for lens in repo.list_lenses() if lens["key"] == "architecture"]
    assert len(active_arch) == 1
    assert active_arch[0]["id"] == custom_v2["id"]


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


def test_concurrent_migrate_threads_and_processes(tmp_path: Path) -> None:
    """M7: 4 threads/processos rodando migrate() simultaneamente no mesmo banco novo."""
    # 4 threads simultâneas
    thread_db_path = tmp_path / "threads" / "destilador.sqlite"

    def _run_migrate() -> list[str]:
        return Database(thread_db_path).migrate()

    with ThreadPoolExecutor(max_workers=4) as executor:
        thread_results = list(executor.map(lambda _: _run_migrate(), range(4)))

    applied_flat = [v for res in thread_results for v in res]
    assert applied_flat == [
        "0001_initial.sql",
        "0002_indexes_and_triggers.sql",
        "0003_transcript_highlights.sql",
        "0004_collections_and_tags.sql",
        "0005_job_indexes.sql",
        "0006_sources_lookup_indexes.sql",
        "0007_embeddings_binary_index.sql",
        "0008_job_asr_windows.sql",
        "0009_export_sources.sql",
        "0010_highlight_review_state.sql",
        "0011_document_extract_method.sql",
        "0012_sources_unique_active_indexes.sql",
        "0013_highlight_query_indexes.sql",
        "0014_embeddings_source_id.sql",
    ]
    tdb = Database(thread_db_path)
    assert tdb.integrity_check() is True
    assert len(LensRepository(tdb).list_lenses()) == 5

    # 4 processos OS simultâneos
    proc_db_path = tmp_path / "procs" / "destilador.sqlite"
    script = (
        "from pathlib import Path; "
        "from packages.storage.db import Database; "
        f"Database(Path({str(proc_db_path)!r})).migrate()"
    )
    procs = [
        subprocess.Popen(
            [sys.executable, "-c", script],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        for _ in range(4)
    ]
    for proc in procs:
        _out, err = proc.communicate(timeout=30)
        assert proc.returncode == 0, f"migrate() em processo paralelo falhou: {err}"

    pdb = Database(proc_db_path)
    assert pdb.integrity_check() is True
    versions = [m["version"] for m in pdb.applied_migrations()]
    assert versions == [
        "0001_initial.sql",
        "0002_indexes_and_triggers.sql",
        "0003_transcript_highlights.sql",
        "0004_collections_and_tags.sql",
        "0005_job_indexes.sql",
        "0006_sources_lookup_indexes.sql",
        "0007_embeddings_binary_index.sql",
        "0008_job_asr_windows.sql",
        "0009_export_sources.sql",
        "0010_highlight_review_state.sql",
        "0011_document_extract_method.sql",
        "0012_sources_unique_active_indexes.sql",
        "0013_highlight_query_indexes.sql",
        "0014_embeddings_source_id.sql",
    ]


def test_migrate_creates_pre_upgrade_backup_when_pending_migration_exists(tmp_path: Path) -> None:
    """M7: cria backup pré-upgrade em pre_upgrade_backups quando há nova migração pendente."""
    mig_dir = tmp_path / "migrations"
    src_mig_dir = Path("packages/storage/migrations").resolve()
    shutil.copytree(src_mig_dir, mig_dir)

    db_path = tmp_path / "data" / "destilador.sqlite"
    db = Database(db_path, migrations_dir=mig_dir)
    db.migrate()
    SourceRepository(db).create_source(
        kind="upload", title="Antes do Upgrade", permission_basis="owner"
    )

    pre_upgrade_dir = db_path.parent / "pre_upgrade_backups"
    assert not pre_upgrade_dir.exists()

    (mig_dir / "0012_add_extra_table.sql").write_text(
        "CREATE TABLE IF NOT EXISTS extra_upgrade_check (id TEXT PRIMARY KEY);\n",
        encoding="utf-8",
    )
    applied = db.migrate()
    assert applied == ["0012_add_extra_table.sql"]

    backups = list(pre_upgrade_dir.glob("*.sqlite"))
    assert len(backups) == 1
    assert len(list(pre_upgrade_dir.glob("*.manifest.json"))) == 1

    # Confirma que o backup pré-upgrade preserva o estado anterior à migração 0003
    conn = sqlite3.connect(str(backups[0]))
    try:
        has_extra = conn.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='extra_upgrade_check'"
        ).fetchone()
        assert has_extra is None
        titles = [r[0] for r in conn.execute("SELECT title FROM sources").fetchall()]
        assert titles == ["Antes do Upgrade"]
    finally:
        conn.close()


def test_create_custom_lens_rejects_reserved_native_keys(tmp_path: Path) -> None:
    """L3: lente customizada não pode sobrescrever chaves das 5 lentes nativas."""
    db = _make_db(tmp_path)
    repo = LensRepository(db)

    for reserved in ("technical", "practical", "knowledge", "critical", "opportunity", "Technical"):
        with pytest.raises(DestiladorError) as exc_info:
            repo.create_custom_lens(
                key=reserved,
                title="Tentativa Sobrescrita",
                description="Não deveria ser permitida",
                prompt="Prompt malicioso",
            )
        assert exc_info.value.code == ErrorCode.CONFLICT
        assert exc_info.value.status_code == 409

    lenses = repo.list_lenses()
    assert len(lenses) == 5
    assert all(lens["version"] == 1 for lens in lenses)


def test_list_sources_composite_cursor_preserves_ties(tmp_path: Path) -> None:
    """L8: paginação por cursor composto não pula itens com mesmo created_at."""
    db = _make_db(tmp_path)
    repo = SourceRepository(db)

    same_ts = "2026-12-24T12:00:00.000000Z"
    created_ids: list[str] = []
    for idx in range(5):
        src = repo.create_source(kind="upload", title=f"Fonte {idx}", permission_basis="owner")
        created_ids.append(src["id"])

    with db.connect() as conn:
        conn.execute("UPDATE sources SET created_at = ?", (same_ts,))

    collected: list[str] = []
    cursor: str | None = None
    pages = 0
    while True:
        page = repo.list_sources(limit=2, cursor=cursor)
        pages += 1
        collected.extend(item["id"] for item in page["items"])
        cursor = page["next_cursor"]
        if cursor is None:
            break
        assert "|" in cursor

    assert pages == 3
    assert len(collected) == 5
    assert set(collected) == set(created_ids)
    assert collected == sorted(created_ids, reverse=True)


def test_migration_0011_upgrades_existing_db_without_data_loss(tmp_path: Path) -> None:
    """Migração 0011 estende transcripts.method preservando dados e chaves estrangeiras."""
    src_mig_dir = Path("packages/storage/migrations").resolve()
    mig_dir = tmp_path / "migrations"
    mig_dir.mkdir()

    # Copia apenas 0001..0010 inicialmente.
    for sql_file in sorted(src_mig_dir.glob("*.sql")):
        if sql_file.name != "0011_document_extract_method.sql":
            shutil.copy2(sql_file, mig_dir / sql_file.name)

    db = Database(tmp_path / "upgrade.sqlite", migrations_dir=mig_dir)
    db.migrate()

    src = SourceRepository(db).create_source(
        kind="subtitle", title="Legenda Pré-Upgrade", permission_basis="owner"
    )
    now = utc_now_iso()
    tr_id = new_uuid()
    seg_id = new_uuid()
    run_id = new_uuid()
    ins_id = new_uuid()
    hl_id = new_uuid()

    with db.connect() as conn:
        lens_id = conn.execute("SELECT id FROM lenses WHERE key = 'technical'").fetchone()["id"]
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'human_caption', 'pt-BR', 'hash-pre', ?)",
            (tr_id, src["id"], now),
        )
        conn.execute(
            "INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text) "
            "VALUES (?, ?, 0, 0, 1500, 'Segmento existente')",
            (seg_id, tr_id),
        )
        conn.execute(
            "INSERT INTO runs ("
            "id, source_id, transcript_id, lens_id, lens_version, provider, model, "
            "prompt_hash, status, created_at"
            ") VALUES (?, ?, ?, ?, 1, 'mock', 'mock-1', 'ph', 'succeeded', ?)",
            (run_id, src["id"], tr_id, lens_id, now),
        )
        conn.execute(
            "INSERT INTO insights "
            "(id, run_id, title, claim, kind, support_kind, relevance, status, created_at) "
            "VALUES (?, ?, 'Insight', 'Claim', 'concept', 'direct', 2, 'valid', ?)",
            (ins_id, run_id, now),
        )
        conn.execute(
            "INSERT INTO evidence (insight_id, segment_id, quote, position) "
            "VALUES (?, ?, 'Segmento existente', 0)",
            (ins_id, seg_id),
        )
        conn.execute(
            "INSERT INTO transcript_highlights "
            "(id, source_id, transcript_id, segment_id, start_ms, end_ms, quote, note, created_at) "
            "VALUES (?, ?, ?, ?, 0, 1500, 'Segmento existente', 'Nota', ?)",
            (hl_id, src["id"], tr_id, seg_id, now),
        )

    # Aplica migração 0011 sobre banco populado.
    shutil.copy2(
        src_mig_dir / "0011_document_extract_method.sql",
        mig_dir / "0011_document_extract_method.sql",
    )
    applied = db.migrate()
    assert applied == ["0011_document_extract_method.sql"]
    assert db.integrity_check() is True

    doc_src = SourceRepository(db).create_source(
        kind="document", title="Documento Pós-Upgrade", permission_basis="owner"
    )
    doc_tr_id = new_uuid()
    with db.connect() as conn:
        assert (
            conn.execute("SELECT COUNT(*) FROM transcripts WHERE id = ?", (tr_id,)).fetchone()[0]
            == 1
        )
        assert (
            conn.execute("SELECT COUNT(*) FROM segments WHERE id = ?", (seg_id,)).fetchone()[0] == 1
        )
        assert conn.execute("SELECT COUNT(*) FROM runs WHERE id = ?", (run_id,)).fetchone()[0] == 1
        assert (
            conn.execute("SELECT COUNT(*) FROM insights WHERE id = ?", (ins_id,)).fetchone()[0] == 1
        )
        assert (
            conn.execute(
                "SELECT COUNT(*) FROM evidence WHERE insight_id = ?", (ins_id,)
            ).fetchone()[0]
            == 1
        )
        assert (
            conn.execute(
                "SELECT COUNT(*) FROM transcript_highlights WHERE id = ?", (hl_id,)
            ).fetchone()[0]
            == 1
        )

        # Novo método 'document_extract' é aceito.
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'document_extract', 'pt-BR', 'hash-doc', ?)",
            (doc_tr_id, doc_src["id"], now),
        )

    # Método inválido continua rejeitado pela constraint CHECK.
    with pytest.raises(sqlite3.IntegrityError):
        with db.connect() as conn:
            conn.execute(
                "INSERT INTO transcripts "
                "(id, source_id, method, language, content_hash, created_at) "
                "VALUES (?, ?, 'invalid_method', 'pt-BR', 'hash-bad', ?)",
                (new_uuid(), doc_src["id"], now),
            )
