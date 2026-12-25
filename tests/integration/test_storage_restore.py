"""Testes de integração de backup consistente e restore em staging (AC-16)."""

import json
from pathlib import Path

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.storage.db import Database
from packages.storage.repositories import NoteRepository, SourceRepository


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
