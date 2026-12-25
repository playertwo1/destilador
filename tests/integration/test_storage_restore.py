"""Testes de integração de backup consistente e restore em staging (AC-16)."""

import json
import os
import sqlite3
from pathlib import Path

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.storage.db import _REQUIRED_RESTORE_TABLES, Database
from packages.storage.repositories import NoteRepository, SessionRepository, SourceRepository


def test_backup_and_restore_from_staging_roundtrip(tmp_path: Path) -> None:
    db_path = tmp_path / "data" / "destilador.sqlite"
    backup_dir = tmp_path / "backups"

    db = Database(db_path)
    db.migrate()

    sources = SourceRepository(db)
    notes = NoteRepository(db)
    src = sources.create_source(kind="upload", title="Palestra Original", permission_basis="owner")
    notes.create_note(src["id"], "Nota importante antes do backup.")

    backup_info = db.backup(backup_dir)
    assert backup_info["filename"].endswith(".sqlite")
    assert len(str(backup_info["db_sha256"])) == 64

    manifest_file = backup_dir / f"destilador-backup-{backup_info['backup_id']}.manifest.json"
    manifest_data = json.loads(manifest_file.read_text(encoding="utf-8"))
    # Manifest público nunca vaza caminho absoluto
    assert "backup_path" not in manifest_data
    assert manifest_data["db_sha256"] == backup_info["db_sha256"]

    # Altera o banco ativo após o backup
    sources.create_source(kind="upload", title="Fonte Pós-Backup", permission_basis="owner")
    assert sources.get_source(src["id"]) is not None
    sources.soft_delete_source(src["id"])
    assert sources.get_source(src["id"]) is None

    # Restaura via staging validando SHA-256
    restore_result = db.restore_from_staging(
        Path(str(backup_info["backup_path"])),
        expected_sha256=str(backup_info["db_sha256"]),
    )
    assert restore_result["restored"] is True
    assert db.integrity_check() is True

    restored_src = sources.get_source(src["id"])
    assert restored_src is not None
    assert restored_src["title"] == "Palestra Original"
    assert len(notes.list_notes(src["id"])) == 1
    assert len(sources.list_sources()["items"]) == 1


def test_corrupt_backup_restore_leaves_active_db_intact(tmp_path: Path) -> None:
    db_path = tmp_path / "data" / "destilador.sqlite"
    backup_dir = tmp_path / "backups"

    db = Database(db_path)
    db.migrate()
    sources = SourceRepository(db)
    src = sources.create_source(kind="upload", title="Dado Integro", permission_basis="owner")

    valid_backup = db.backup(backup_dir)

    # Cria um arquivo de backup corrompido
    corrupt_file = tmp_path / "corrupt.sqlite"
    corrupt_file.write_bytes(b"SQLite format 3\x00LIXO_CORROMPIDO")

    with pytest.raises(DestiladorError) as exc_info:
        db.restore_from_staging(corrupt_file)
    assert exc_info.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_info.value.status_code == 422

    # Tentativa com checksum divergente também deve falhar sem tocar no DB ativo
    with pytest.raises(DestiladorError) as exc_info_sha:
        db.restore_from_staging(
            Path(str(valid_backup["backup_path"])),
            expected_sha256="0" * 64,
        )
    assert exc_info_sha.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_info_sha.value.status_code == 422

    # Banco ativo continua 100% íntegro
    assert db.integrity_check() is True
    kept = sources.get_source(src["id"])
    assert kept is not None
    assert kept["title"] == "Dado Integro"


def test_zero_byte_and_empty_schema_backup_rejected(tmp_path: Path) -> None:
    """H4: rejeita backup de 0 byte e SQLite válido sem esquema/migrações do Destilador."""
    db_path = tmp_path / "data" / "destilador.sqlite"
    db = Database(db_path)
    db.migrate()
    sources = SourceRepository(db)
    src = sources.create_source(
        kind="upload", title="Biblioteca Protegida", permission_basis="owner"
    )

    # Arquivo de 0 byte
    empty_file = tmp_path / "empty.sqlite"
    empty_file.write_bytes(b"")
    with pytest.raises(DestiladorError) as exc_empty:
        db.restore_from_staging(empty_file)
    assert exc_empty.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_empty.value.status_code == 422

    # SQLite válido, porém vazio (sem schema do Destilador)
    no_schema_file = tmp_path / "no_schema.sqlite"
    conn = sqlite3.connect(str(no_schema_file))
    try:
        conn.execute("CREATE TABLE outra_coisa (id INTEGER PRIMARY KEY)")
        conn.commit()
    finally:
        conn.close()
    with pytest.raises(DestiladorError) as exc_no_schema:
        db.restore_from_staging(no_schema_file)
    assert exc_no_schema.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_no_schema.value.status_code == 422

    # SQLite com tabelas obrigatórias, mas 0 migrações aplicadas
    zero_mig_file = tmp_path / "zero_migrations.sqlite"
    conn = sqlite3.connect(str(zero_mig_file))
    try:
        for table in _REQUIRED_RESTORE_TABLES:
            conn.execute(f"CREATE TABLE {table} (id TEXT PRIMARY KEY)")
        conn.commit()
    finally:
        conn.close()
    with pytest.raises(DestiladorError) as exc_zero_mig:
        db.restore_from_staging(zero_mig_file)
    assert exc_zero_mig.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_zero_mig.value.status_code == 422

    # Biblioteca ativa permanece 100% preservada
    assert db.integrity_check() is True
    kept = sources.get_source(src["id"])
    assert kept is not None
    assert kept["title"] == "Biblioteca Protegida"


def test_restore_auto_validates_sibling_manifest_sha256(tmp_path: Path) -> None:
    """H4: sem expected_sha256 explícito, valida automaticamente o manifest irmão."""
    db_path = tmp_path / "data" / "destilador.sqlite"
    backup_dir = tmp_path / "backups"

    db = Database(db_path)
    db.migrate()
    sources = SourceRepository(db)
    src = sources.create_source(kind="upload", title="Original", permission_basis="owner")
    backup_info = db.backup(backup_dir)
    backup_path = Path(str(backup_info["backup_path"]))

    # Adultera o arquivo de backup mantendo-o um SQLite válido
    conn = sqlite3.connect(str(backup_path))
    try:
        conn.execute("UPDATE sources SET title = 'Adulterado' WHERE id = ?", (src["id"],))
        conn.commit()
    finally:
        conn.close()

    # Manifest irmão <stem>.manifest.json detecta a adulteração
    with pytest.raises(DestiladorError) as exc_info:
        db.restore_from_staging(backup_path)
    assert exc_info.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_info.value.status_code == 422

    # Também funciona para manifest_*.json com filename correspondente
    direct_manifest = backup_dir / f"destilador-backup-{backup_info['backup_id']}.manifest.json"
    alt_manifest = backup_dir / "manifest_custom.json"
    alt_manifest.write_text(direct_manifest.read_text(encoding="utf-8"), encoding="utf-8")
    direct_manifest.unlink()

    with pytest.raises(DestiladorError) as exc_alt:
        db.restore_from_staging(backup_path)
    assert exc_alt.value.code == ErrorCode.BACKUP_CORRUPT
    assert exc_alt.value.status_code == 422

    assert sources.get_source(src["id"])["title"] == "Original"


def test_restore_revokes_all_sessions_preventing_reactivation(tmp_path: Path) -> None:
    """M5: token revogado antes do restore (e sessões antigas do backup) ficam inválidos."""
    db_path = tmp_path / "data" / "destilador.sqlite"
    backup_dir = tmp_path / "backups"

    db = Database(db_path)
    db.migrate()
    sessions = SessionRepository(db)

    revoked_later = sessions.create_session(label="notebook-antigo", ttl_seconds=3600)
    other_session = sessions.create_session(label="celular-antigo", ttl_seconds=3600)

    # Backup capturado enquanto ambas as sessões ainda estavam ativas
    backup_info = db.backup(backup_dir)

    # Revoga o token antes do restore
    assert sessions.revoke_session(revoked_later["id"]) is True
    assert sessions.verify_token(revoked_later["token"]) is None

    db.restore_from_staging(
        Path(str(backup_info["backup_path"])),
        expected_sha256=str(backup_info["db_sha256"]),
    )

    assert sessions.verify_token(revoked_later["token"]) is None
    assert sessions.verify_token(other_session["token"]) is None
    for row in sessions.list_sessions():
        assert row["revoked_at"] is not None


def test_restore_succeeds_with_open_connection_and_permission_error_fallback(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """M6: restore conclui sem erro 500 mesmo com outra conexão aberta no banco ativo."""
    db_path = tmp_path / "data" / "destilador.sqlite"
    backup_dir = tmp_path / "backups"

    db = Database(db_path)
    db.migrate()
    sources = SourceRepository(db)
    original = sources.create_source(kind="upload", title="Estado Backup", permission_basis="owner")
    backup_info = db.backup(backup_dir)

    extra = sources.create_source(kind="upload", title="Estado Posterior", permission_basis="owner")

    # Mantém outra conexão aberta no banco ativo (cenário Windows multi-processo)
    other_conn = sqlite3.connect(str(db_path))
    try:
        assert other_conn.execute("SELECT COUNT(*) FROM sources").fetchone()[0] == 2
        result = db.restore_from_staging(
            Path(str(backup_info["backup_path"])),
            expected_sha256=str(backup_info["db_sha256"]),
        )
        assert result["restored"] is True
        assert db.integrity_check() is True
        assert sources.get_source(original["id"]) is not None
        assert sources.get_source(extra["id"]) is None
    finally:
        other_conn.close()

    # Exercita deterministicamente o fallback via sqlite3.Connection.backup
    extra2 = sources.create_source(kind="upload", title="Pós-Fallback", permission_basis="owner")

    def _raise_permission_error(*_args: object, **_kwargs: object) -> None:
        raise PermissionError("Arquivo em uso por outro processo")

    monkeypatch.setattr(os, "replace", _raise_permission_error)

    result_fallback = db.restore_from_staging(
        Path(str(backup_info["backup_path"])),
        expected_sha256=str(backup_info["db_sha256"]),
    )
    assert result_fallback["restored"] is True
    assert db.integrity_check() is True
    assert sources.get_source(original["id"]) is not None
    assert sources.get_source(extra2["id"]) is None
