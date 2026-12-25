param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("upgrade", "rollback")]
    [string]$Action,

    [string]$DataDir = $(if ($env:DESTILADOR_DATA_DIR) { $env:DESTILADOR_DATA_DIR } else { Join-Path $env:LOCALAPPDATA "Destilador\data" }),

    [string]$BackupDir = "",

    [string]$BackupFile = "",

    [string]$ExpectedSha256 = "",

    [string]$DbName = "destilador.db",

    [switch]$AllowNewDb
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$VenvPython = Join-Path $RepoRoot ".venv\Scripts\python.exe"
$PyCmd = if (Test-Path $VenvPython) { $VenvPython } else { "python" }

if (-not $BackupDir) {
    $BackupDir = Join-Path $DataDir "pre_upgrade_backups"
}

$PointerPath = Join-Path $BackupDir "last_pre_upgrade_backup.json"

New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null

$env:PYTHONPATH = $RepoRoot
$AllowNewDbFlag = if ($AllowNewDb) { "1" } else { "0" }

if ($Action -eq "upgrade") {
    $PyScript = @'
import json
import sys
from pathlib import Path
from packages.storage.db import Database
from services.api.config import ApiConfig

data_dir = Path(sys.argv[1])
backup_dir = Path(sys.argv[2])
pointer_path = Path(sys.argv[3])
db_name = sys.argv[4]
allow_new_db = sys.argv[5] == "1"

if not db_name or db_name == "destilador.db":
    db_path = ApiConfig.from_env(data_dir=data_dir).db_path
else:
    db_path = data_dir / db_name

db_exists = db_path.is_file() and db_path.stat().st_size > 0
if not db_exists and not allow_new_db:
    print(
        json.dumps(
            {
                "ok": False,
                "error": "db_not_found",
                "db_path": str(db_path),
                "message": (
                    "Banco de dados nao encontrado. "
                    "Passe -AllowNewDb para inicializar um banco novo."
                ),
            },
            ensure_ascii=False,
        )
    )
    raise SystemExit(1)


def _load_valid_pointer(p_path: Path, b_dir: Path) -> dict | None:
    if not p_path.is_file():
        return None
    try:
        data = json.loads(p_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    fname = data.get("filename")
    sha = data.get("db_sha256")
    if (
        isinstance(fname, str)
        and fname.strip()
        and isinstance(sha, str)
        and len(sha.strip()) == 64
        and (b_dir / fname).is_file()
    ):
        return data
    return None


db = Database(db_path)
sql_files = sorted(db.migrations_dir.glob("*.sql"))
applied_versions = {row["version"] for row in db.applied_migrations()} if db_exists else set()
pending_migrations = [f.name for f in sql_files if f.name not in applied_versions]

existing_pointer = _load_valid_pointer(pointer_path, backup_dir) if db_exists else None

if db_exists and not pending_migrations and existing_pointer is not None:
    if not db.integrity_check():
        print(json.dumps({"ok": False, "error": "integrity_check_failed"}, ensure_ascii=False))
        raise SystemExit(2)

    result = {
        "ok": True,
        "action": "upgrade",
        "backup_created": False,
        "backup_filename": existing_pointer["filename"],
        "backup_sha256": existing_pointer["db_sha256"],
        "migrations_applied": [],
        "applied_migrations": [],
        "pointer_preserved": True,
        "integrity_check": True,
    }
    print(json.dumps(result, indent=2, ensure_ascii=False))
    raise SystemExit(0)

backup_info = None
if db_exists:
    backup_info = db.backup(backup_dir)
    pointer = {
        "backup_id": backup_info["backup_id"],
        "filename": backup_info["filename"],
        "db_sha256": backup_info["db_sha256"],
        "bytes": backup_info["bytes"],
        "created_at": backup_info["created_at"],
        "db_name": db_path.name,
    }
    pointer_path.write_text(
        json.dumps(pointer, indent=2, ensure_ascii=False),
        encoding="utf-8",
    )

applied = db.migrate()
if not db.integrity_check():
    print(json.dumps({"ok": False, "error": "integrity_check_failed"}, ensure_ascii=False))
    raise SystemExit(2)

result = {
    "ok": True,
    "action": "upgrade",
    "backup_created": backup_info is not None,
    "backup_filename": backup_info["filename"] if backup_info else None,
    "backup_sha256": backup_info["db_sha256"] if backup_info else None,
    "migrations_applied": applied,
    "applied_migrations": applied,
    "pointer_preserved": False,
    "integrity_check": True,
}
print(json.dumps(result, indent=2, ensure_ascii=False))
'@
    $Output = $PyScript | & $PyCmd - $DataDir $BackupDir $PointerPath $DbName $AllowNewDbFlag
    if ($LASTEXITCODE -ne 0) {
        if ($Output) { Write-Error "$Output" }
        exit $LASTEXITCODE
    }
    Write-Output $Output
    exit 0
}

if ($Action -eq "rollback") {
    $PyScript = @'
import json
import sqlite3
import sys
from pathlib import Path
from packages.storage.db import Database, _find_sibling_manifest_sha256
from services.api.config import ApiConfig

data_dir = Path(sys.argv[1])
backup_dir = Path(sys.argv[2])
pointer_path = Path(sys.argv[3])
db_name = sys.argv[4]
explicit_backup = sys.argv[5] if len(sys.argv) > 5 else ""
explicit_sha256 = sys.argv[6].strip() if len(sys.argv) > 6 else ""

if not db_name or db_name == "destilador.db":
    db_path = ApiConfig.from_env(data_dir=data_dir).db_path
else:
    db_path = data_dir / db_name

expected_sha256 = explicit_sha256 or None
if explicit_backup:
    backup_file = Path(explicit_backup)
else:
    if not pointer_path.is_file():
        print(json.dumps({"ok": False, "error": "pointer_not_found"}, ensure_ascii=False))
        raise SystemExit(1)
    pointer = json.loads(pointer_path.read_text(encoding="utf-8"))
    filename = pointer.get("filename")
    if not isinstance(filename, str) or not filename.strip():
        print(json.dumps({"ok": False, "error": "invalid_pointer"}, ensure_ascii=False))
        raise SystemExit(1)
    backup_file = backup_dir / filename
    if not expected_sha256:
        raw_sha = pointer.get("db_sha256")
        if isinstance(raw_sha, str) and raw_sha.strip():
            expected_sha256 = raw_sha.strip()

if not expected_sha256 and backup_file.is_file():
    expected_sha256 = _find_sibling_manifest_sha256(backup_file)

if not expected_sha256:
    print(
        json.dumps(
            {
                "ok": False,
                "error": "missing_sha256_or_manifest",
                "message": (
                    "Rollback abortado: forneca -ExpectedSha256, ponteiro valido "
                    "ou manifest irmao com db_sha256."
                ),
            },
            ensure_ascii=False,
        )
    )
    raise SystemExit(1)

db = Database(db_path)
restore_result = db.restore_from_staging(backup_file, expected_sha256=expected_sha256)

if not db.integrity_check():
    print(json.dumps({"ok": False, "error": "integrity_check_failed"}, ensure_ascii=False))
    raise SystemExit(2)

conn = sqlite3.connect(str(db_path))
try:
    fk_errors = conn.execute("PRAGMA foreign_key_check").fetchall()
finally:
    conn.close()

if fk_errors:
    print(json.dumps({"ok": False, "error": "foreign_key_check_failed"}, ensure_ascii=False))
    raise SystemExit(2)

result = {
    "ok": True,
    "action": "rollback",
    "restored": restore_result["restored"],
    "backup_filename": backup_file.name,
    "db_sha256": restore_result["db_sha256"],
    "bytes": restore_result["bytes"],
    "integrity_check": True,
    "foreign_key_check": True,
}
print(json.dumps(result, indent=2, ensure_ascii=False))
'@
    $Output = $PyScript | & $PyCmd - $DataDir $BackupDir $PointerPath $DbName $BackupFile $ExpectedSha256
    if ($LASTEXITCODE -ne 0) {
        if ($Output) { Write-Error "$Output" }
        exit $LASTEXITCODE
    }
    Write-Output $Output
    exit 0
}
