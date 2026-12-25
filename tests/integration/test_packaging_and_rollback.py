"""Testes de integração de doctor -Json, empacotamento Windows e upgrade/rollback."""

import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

from packages.domain.version import APP_VERSION
from packages.storage.db import Database
from packages.storage.repositories import NoteRepository, SourceRepository
from services.api.app import create_app

pytestmark = pytest.mark.skipif(
    sys.platform != "win32",
    reason="Scripts PowerShell de empacotamento/doctor/rollback são específicos de Windows",
)

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"


def _run_ps1(
    script_name: str,
    args: list[str],
    env_extra: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    # Evita que powershell.exe 5.1 herde PSModulePath do pwsh 7 (quebra Get-FileHash).
    env = {k: v for k, v in os.environ.items() if k.lower() != "psmodulepath"}
    if env_extra:
        env.update(env_extra)
    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(SCRIPTS_DIR / script_name),
        *args,
    ]
    return subprocess.run(
        cmd,
        cwd=str(REPO_ROOT),
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=120,
        check=False,
    )


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def test_doctor_json_succeeds_and_never_leaks_secret_token(tmp_path: Path) -> None:
    secret = "SEGREDO_DOCTOR_123"
    data_dir = tmp_path / "data"
    proc = _run_ps1(
        "doctor.ps1",
        ["-Json", "-DataDir", str(data_dir), "-ApiPort", "18765"],
        env_extra={"DESTILADOR_BOOTSTRAP_TOKEN": secret},
    )
    assert proc.returncode == 0, f"stdout={proc.stdout}\nstderr={proc.stderr}"
    assert secret not in proc.stdout
    assert secret not in proc.stderr

    payload = json.loads(proc.stdout)
    assert payload["app_version"] == APP_VERSION
    assert payload["status"] == "ok"
    assert payload["failures"] == 0

    check_ids = {item["id"] for item in payload["checks"]}
    expected_ids = {
        "python",
        "venv",
        "ffmpeg",
        "ffprobe",
        "sqlite_fts5",
        "disk",
        "faster_whisper",
        "ollama",
        "flutter",
        "data_dir_writable",
        "api_health",
    }
    assert expected_ids.issubset(check_ids)


def test_upgrade_and_rollback_preserves_and_restores_data(tmp_path: Path) -> None:
    data_dir = tmp_path / "data"
    backup_dir = tmp_path / "backups"

    # Cria o banco real via create_app (que cria destilador.db)
    create_app(data_dir=data_dir, bootstrap_token="test-upgrade-tok")
    db_path = data_dir / "destilador.db"
    assert db_path.is_file()

    db = Database(db_path)
    sources = SourceRepository(db)
    notes = NoteRepository(db)

    original = sources.create_source(
        kind="upload",
        title="Fonte Pre-Upgrade",
        permission_basis="owner",
    )
    notes.create_note(original["id"], "Nota critica antes do upgrade.")

    upgrade_proc = _run_ps1(
        "upgrade_rollback.ps1",
        [
            "-Action",
            "upgrade",
            "-DataDir",
            str(data_dir),
            "-BackupDir",
            str(backup_dir),
        ],
    )
    assert upgrade_proc.returncode == 0, (
        f"stdout={upgrade_proc.stdout}\nstderr={upgrade_proc.stderr}"
    )
    upgrade_info = json.loads(upgrade_proc.stdout)
    assert upgrade_info["ok"] is True
    assert upgrade_info["backup_created"] is True
    assert upgrade_info["integrity_check"] is True

    pointer_path = backup_dir / "last_pre_upgrade_backup.json"
    assert pointer_path.is_file()
    pointer_before = pointer_path.read_text(encoding="utf-8")
    pointer = json.loads(pointer_before)
    assert pointer["filename"] == upgrade_info["backup_filename"]
    assert len(pointer["db_sha256"]) == 64

    # M1: repetir upgrade sem migrações pendentes preserva o ponteiro original
    second_upgrade_proc = _run_ps1(
        "upgrade_rollback.ps1",
        [
            "-Action",
            "upgrade",
            "-DataDir",
            str(data_dir),
            "-BackupDir",
            str(backup_dir),
        ],
    )
    assert second_upgrade_proc.returncode == 0, (
        f"stdout={second_upgrade_proc.stdout}\nstderr={second_upgrade_proc.stderr}"
    )
    second_info = json.loads(second_upgrade_proc.stdout)
    assert second_info["ok"] is True
    assert second_info["migrations_applied"] == []
    assert second_info["pointer_preserved"] is True
    assert second_info["backup_created"] is False
    assert pointer_path.read_text(encoding="utf-8") == pointer_before

    # M5: rollback via -BackupFile sem SHA-256 nem manifest irmão deve falhar
    unverified_dir = tmp_path / "unverified"
    unverified_dir.mkdir(parents=True, exist_ok=True)
    unverified_backup = unverified_dir / "raw_copy.sqlite"
    unverified_backup.write_bytes((backup_dir / pointer["filename"]).read_bytes())
    bad_rollback_proc = _run_ps1(
        "upgrade_rollback.ps1",
        [
            "-Action",
            "rollback",
            "-DataDir",
            str(data_dir),
            "-BackupDir",
            str(backup_dir),
            "-BackupFile",
            str(unverified_backup),
        ],
    )
    assert bad_rollback_proc.returncode != 0

    # C1: upgrade em DataDir sem banco e sem -AllowNewDb deve falhar
    missing_db_proc = _run_ps1(
        "upgrade_rollback.ps1",
        [
            "-Action",
            "upgrade",
            "-DataDir",
            str(tmp_path / "empty_data"),
            "-BackupDir",
            str(tmp_path / "empty_backups"),
        ],
    )
    assert missing_db_proc.returncode != 0

    # Simula mutações após o upgrade
    sources.create_source(
        kind="upload",
        title="Fonte Pos-Upgrade Indesejada",
        permission_basis="owner",
    )
    sources.soft_delete_source(original["id"])
    assert sources.get_source(original["id"]) is None

    rollback_proc = _run_ps1(
        "upgrade_rollback.ps1",
        [
            "-Action",
            "rollback",
            "-DataDir",
            str(data_dir),
            "-BackupDir",
            str(backup_dir),
        ],
    )
    assert rollback_proc.returncode == 0, (
        f"stdout={rollback_proc.stdout}\nstderr={rollback_proc.stderr}"
    )
    rollback_info = json.loads(rollback_proc.stdout)
    assert rollback_info["ok"] is True
    assert rollback_info["restored"] is True
    assert rollback_info["integrity_check"] is True
    assert rollback_info["foreign_key_check"] is True

    assert db.integrity_check() is True
    restored = sources.get_source(original["id"])
    assert restored is not None
    assert restored["title"] == "Fonte Pre-Upgrade"
    assert len(notes.list_notes(original["id"])) == 1
    assert len(sources.list_sources()["items"]) == 1


def test_package_windows_skip_flutter_creates_verified_bundle_and_sums(tmp_path: Path) -> None:
    out_dir = tmp_path / "dist_windows"
    proc = _run_ps1(
        "package_windows.ps1",
        ["-SkipFlutterBuild", "-OutDir", str(out_dir)],
    )
    assert proc.returncode == 0, f"stdout={proc.stdout}\nstderr={proc.stderr}"

    bundle_name = f"destilador-{APP_VERSION}-windows-x64"
    bundle_dir = out_dir / bundle_name
    zip_path = out_dir / f"{bundle_name}.zip"
    sums_path = out_dir / "SHA256SUMS.txt"
    manifest_path = out_dir / "manifest.json"

    assert bundle_dir.is_dir()
    assert zip_path.is_file()
    assert sums_path.is_file()
    assert manifest_path.is_file()

    assert (bundle_dir / "INSTALL_README.txt").is_file()
    assert (bundle_dir / "pyproject.toml").is_file()
    assert (bundle_dir / ".env.example").is_file()
    assert (bundle_dir / "scripts" / "doctor.ps1").is_file()
    assert (bundle_dir / "scripts" / "run.ps1").is_file()
    assert (bundle_dir / "scripts" / "upgrade_rollback.ps1").is_file()

    # Garante que caches Python não vazaram para o bundle
    assert not any(p.name == "__pycache__" for p in bundle_dir.rglob("*"))
    assert not any(p.suffix == ".pyc" for p in bundle_dir.rglob("*"))

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert manifest["app_version"] == APP_VERSION
    assert manifest["requires_admin"] is False
    assert manifest["flutter_included"] is False
    assert manifest["zip_sha256"] == _sha256(zip_path)
    assert manifest["file_count"] == len(manifest["files"])

    sums_lines = [
        line.strip()
        for line in sums_path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    assert len(sums_lines) == manifest["file_count"] + 1

    for line in sums_lines:
        expected_hash, rel_path = line.split("  ", 1)
        target = out_dir / rel_path
        assert target.is_file(), f"Arquivo ausente para hash: {target}"
        assert _sha256(target) == expected_hash.lower(), f"Hash divergente: {rel_path}"


def test_package_windows_zip_is_reproducible_across_runs(tmp_path: Path) -> None:
    out_dir_1 = tmp_path / "dist_1"
    out_dir_2 = tmp_path / "dist_2"

    proc_1 = _run_ps1("package_windows.ps1", ["-SkipFlutterBuild", "-OutDir", str(out_dir_1)])
    assert proc_1.returncode == 0, f"stdout={proc_1.stdout}\nstderr={proc_1.stderr}"

    proc_2 = _run_ps1("package_windows.ps1", ["-SkipFlutterBuild", "-OutDir", str(out_dir_2)])
    assert proc_2.returncode == 0, f"stdout={proc_2.stdout}\nstderr={proc_2.stderr}"

    zip_name = f"destilador-{APP_VERSION}-windows-x64.zip"
    assert _sha256(out_dir_1 / zip_name) == _sha256(out_dir_2 / zip_name)
