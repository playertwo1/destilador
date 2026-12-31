"""Conexão SQLite (WAL/FK/FTS5), migrações versionadas, backup e restore em staging."""

import hashlib
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
import threading
import time
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import TypeVar

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso

_MIGRATIONS_DIR = Path(__file__).resolve().parent / "migrations"

_REQUIRED_RESTORE_TABLES: frozenset[str] = frozenset(
    {
        "schema_migrations",
        "sources",
        "transcripts",
        "segments",
        "lenses",
        "jobs",
        "auth_sessions",
    }
)

_THREAD_LOCKS_GUARD = threading.Lock()
_THREAD_LOCKS: dict[Path, threading.Lock] = {}

_DEFAULT_LENSES: tuple[dict[str, str], ...] = (
    {
        "key": "technical",
        "title": "Técnica",
        "description": "Comandos, ferramentas, bibliotecas, arquiteturas e conceitos técnicos.",
        "prompt": (
            "Extraia comandos, ferramentas, bibliotecas e conceitos técnicos com evidência literal."
            " Preserve código literal apenas se presente na fonte e marque itens incompletos."
        ),
    },
    {
        "key": "practical",
        "title": "Prática",
        "description": "Ações ordenadas, pré-requisitos, passos e cautelas executáveis.",
        "prompt": (
            "Extraia ações ordenadas, pré-requisitos e cautelas. "
            "Diferencie claramente passos descritos na fonte de sugestões inferidas."
        ),
    },
    {
        "key": "knowledge",
        "title": "Conhecimento",
        "description": "Conceito, explicação, aplicação prática e dúvidas em aberto.",
        "prompt": (
            "Extraia conceitos, explicações e aplicações sustentadas pelas evidências. "
            "Não extrapole explicações sem suporte."
        ),
    },
    {
        "key": "critical",
        "title": "Crítica",
        "description": "Tese, argumentos a favor e contra, evidências e ressalvas.",
        "prompt": (
            "Identifique tese, argumentos a favor e contra, evidências e ressalvas. "
            "Quando um lado não aparecer na fonte, indique sua ausência."
        ),
    },
    {
        "key": "opportunity",
        "title": "Oportunidades",
        "description": "Ideias, lacunas e possibilidades inspiradas no conteúdo.",
        "prompt": (
            "Aponte ideias, lacunas e possibilidades aplicáveis. "
            "Rotule explicitamente toda inferência ou hipótese, sem atribuí-la ao autor."
        ),
    },
)


def _sha256_file(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            hasher.update(chunk)
    return hasher.hexdigest()


def _sql_checksum(path: Path) -> str:
    normalized = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


def _get_thread_lock(lock_path: Path) -> threading.Lock:
    resolved = lock_path.resolve()
    with _THREAD_LOCKS_GUARD:
        lock = _THREAD_LOCKS.get(resolved)
        if lock is None:
            lock = threading.Lock()
            _THREAD_LOCKS[resolved] = lock
        return lock


@contextmanager
def _migration_lock(lock_path: Path, timeout_seconds: float = 30.0) -> Iterator[None]:
    """Lock intra-processo e inter-processo via arquivo para serializar migrações."""
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    thread_lock = _get_thread_lock(lock_path)
    deadline = time.monotonic() + timeout_seconds

    if not thread_lock.acquire(timeout=timeout_seconds):
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            "Tempo esgotado aguardando lock de migração do banco de dados.",
            status_code=503,
            retryable=True,
        )

    fh = None
    locked_os = False
    try:
        fh = lock_path.open("a+b")
        fh.seek(0, os.SEEK_END)
        if fh.tell() == 0:
            fh.write(b"\0")
            fh.flush()

        delay = 0.01
        while True:
            try:
                if sys.platform == "win32":
                    import msvcrt

                    fh.seek(0)
                    msvcrt.locking(fh.fileno(), msvcrt.LK_NBLCK, 1)
                else:
                    import fcntl

                    fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                locked_os = True
                break
            except OSError:
                if time.monotonic() >= deadline:
                    raise DestiladorError(
                        ErrorCode.SERVICE_UNAVAILABLE,
                        "Tempo esgotado aguardando lock de migração entre processos.",
                        status_code=503,
                        retryable=True,
                    ) from None
                time.sleep(delay)
                delay = min(delay * 1.5, 0.1)

        yield
    finally:
        if fh is not None:
            if locked_os:
                try:
                    if sys.platform == "win32":
                        import msvcrt

                        fh.seek(0)
                        msvcrt.locking(fh.fileno(), msvcrt.LK_UNLCK, 1)
                    else:
                        import fcntl

                        fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
                except OSError:
                    pass
            fh.close()
        thread_lock.release()


def _split_sql_statements(script: str) -> list[str]:
    """Divide script SQL em instruções completas preservando triggers BEGIN...END."""
    statements: list[str] = []
    buffer: list[str] = []
    for line in script.splitlines(keepends=True):
        buffer.append(line)
        candidate = "".join(buffer)
        if sqlite3.complete_statement(candidate):
            stripped = candidate.strip()
            if _has_executable_sql(stripped):
                statements.append(stripped)
            buffer.clear()
    remainder = "".join(buffer).strip()
    if remainder and _has_executable_sql(remainder):
        statements.append(remainder)
    return statements


def _has_executable_sql(statement: str) -> bool:
    for line in statement.splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("--"):
            return True
    return False


def _non_comment_sql_lines(statement: str) -> list[str]:
    return [
        line.strip()
        for line in statement.splitlines()
        if line.strip() and not line.strip().startswith("--")
    ]


def _is_pragma_foreign_keys_off(statement: str) -> bool:
    lines = _non_comment_sql_lines(statement)
    return len(lines) == 1 and bool(
        re.match(r"(?i)^PRAGMA\s+foreign_keys\s*=\s*(?:OFF|0)\s*;?$", lines[0])
    )


def _is_pragma_foreign_keys(statement: str) -> bool:
    lines = _non_comment_sql_lines(statement)
    return len(lines) == 1 and bool(re.match(r"(?i)^PRAGMA\s+foreign_keys\s*=", lines[0]))


def _read_manifest_sha256(manifest_path: Path, expected_filename: str | None = None) -> str | None:
    """Lê `db_sha256` de um manifest JSON de backup."""
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise DestiladorError(
            ErrorCode.BACKUP_CORRUPT,
            "Manifest de backup inválido ou corrompido.",
            status_code=422,
        ) from exc

    if not isinstance(data, dict):
        raise DestiladorError(
            ErrorCode.BACKUP_CORRUPT,
            "Manifest de backup inválido ou corrompido.",
            status_code=422,
        )

    if expected_filename is not None and data.get("filename") != expected_filename:
        return None

    digest = data.get("db_sha256")
    if not isinstance(digest, str) or not digest.strip():
        raise DestiladorError(
            ErrorCode.BACKUP_CORRUPT,
            "Manifest de backup não contém db_sha256 válido.",
            status_code=422,
        )
    return digest.strip()


def _find_sibling_manifest_sha256(backup_file: Path) -> str | None:
    """Procura manifest irmão do backup (`<stem>.manifest.json` ou `manifest_*.json`)."""
    parent = backup_file.parent
    direct_candidates = (
        parent / f"{backup_file.stem}.manifest.json",
        parent / f"manifest_{backup_file.stem}.json",
    )
    for candidate in direct_candidates:
        if candidate.is_file():
            return _read_manifest_sha256(candidate)

    for candidate in sorted(parent.glob("manifest_*.json")):
        if not candidate.is_file():
            continue
        try:
            data = json.loads(candidate.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        if isinstance(data, dict) and data.get("filename") == backup_file.name:
            digest = data.get("db_sha256")
            if isinstance(digest, str) and digest.strip():
                return digest.strip()
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Manifest de backup não contém db_sha256 válido.",
                status_code=422,
            )

    return None


def _verify_sqlite_file(db_file: Path) -> None:
    """Valida tamanho, integridade, chaves estrangeiras e esquema mínimo do Destilador."""
    if not db_file.is_file() or db_file.stat().st_size == 0:
        raise DestiladorError(
            ErrorCode.BACKUP_CORRUPT,
            "Arquivo de backup ausente ou vazio (0 bytes).",
            status_code=422,
        )

    conn: sqlite3.Connection | None = None
    try:
        conn = sqlite3.connect(str(db_file))
        conn.execute("PRAGMA foreign_keys=ON")
        integrity_row = conn.execute("PRAGMA integrity_check").fetchone()
        if not integrity_row or str(integrity_row[0]).lower() != "ok":
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Backup falhou na verificação de integridade do SQLite.",
                status_code=422,
            )
        fk_errors = conn.execute("PRAGMA foreign_key_check").fetchall()
        if fk_errors:
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Backup falhou na verificação de chaves estrangeiras.",
                status_code=422,
            )

        table_rows = conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall()
        found_tables = {str(row[0]) for row in table_rows}
        missing_tables = sorted(_REQUIRED_RESTORE_TABLES - found_tables)
        if missing_tables:
            missing_list = ", ".join(missing_tables)
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                f"Backup sem esquema válido do Destilador (tabelas ausentes: {missing_list}).",
                status_code=422,
            )

        migration_row = conn.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()
        if not migration_row or int(migration_row[0]) < 1:
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Backup sem migrações aplicadas do Destilador.",
                status_code=422,
            )
    except DestiladorError:
        raise
    except sqlite3.Error as exc:
        raise DestiladorError(
            ErrorCode.BACKUP_CORRUPT,
            "Arquivo de backup inválido ou corrompido.",
            status_code=422,
        ) from exc
    finally:
        if conn is not None:
            conn.close()


def _revoke_all_sessions(db_file: Path, revoked_at: str) -> None:
    """Revoga todas as sessões em um SQLite para impedir reativação pós-restore."""
    conn: sqlite3.Connection | None = None
    try:
        conn = sqlite3.connect(str(db_file), timeout=10.0)
        conn.execute("PRAGMA busy_timeout=10000")
        conn.execute(
            "UPDATE auth_sessions SET revoked_at = COALESCE(revoked_at, ?)",
            (revoked_at,),
        )
        conn.commit()
        journal_row = conn.execute("PRAGMA journal_mode").fetchone()
        if journal_row and str(journal_row[0]).lower() == "wal":
            conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            conn.execute("PRAGMA journal_mode=DELETE")
    finally:
        if conn is not None:
            conn.close()


def _restore_via_backup_api(staged_db: Path, target_db: Path) -> None:
    """Substitui páginas do banco ativo via SQLite Online Backup API em modo WAL."""
    src_conn = sqlite3.connect(str(staged_db), timeout=10.0)
    dst_conn = sqlite3.connect(str(target_db), timeout=10.0)
    try:
        src_conn.execute("PRAGMA busy_timeout=10000")
        dst_conn.execute("PRAGMA busy_timeout=10000")
        dst_conn.execute("PRAGMA journal_mode=WAL")
        dst_conn.execute("PRAGMA foreign_keys=ON")
        src_conn.backup(dst_conn)
        dst_conn.commit()
    finally:
        dst_conn.close()
        src_conn.close()


SQLITE_IN_CHUNK_SIZE = 500
_T = TypeVar("_T")


def chunked(items: Sequence[_T], size: int = SQLITE_IN_CHUNK_SIZE) -> Iterator[list[_T]]:
    """Divide uma sequência em blocos de até `size` elementos para cláusulas SQLite `IN`."""
    if size <= 0:
        raise ValueError("size must be positive")
    items_list = list(items)
    for idx in range(0, len(items_list), size):
        yield items_list[idx : idx + size]


class Database:
    """Gerencia o banco SQLite local com WAL, foreign keys, migrações e backup seguro."""

    def __init__(self, db_path: Path, migrations_dir: Path | None = None) -> None:
        self.db_path = Path(db_path).resolve()
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.migrations_dir = Path(migrations_dir) if migrations_dir else _MIGRATIONS_DIR
        self._wal_configured = False

    @contextmanager
    def connect(self) -> Iterator[sqlite3.Connection]:
        """Abre conexão configurada com WAL, foreign_keys=ON e transação automática."""
        conn = sqlite3.connect(str(self.db_path), timeout=5.0)
        conn.row_factory = sqlite3.Row
        try:
            if not self._wal_configured:
                conn.execute("PRAGMA journal_mode=WAL")
                self._wal_configured = True
            conn.execute("PRAGMA foreign_keys=ON")
            conn.execute("PRAGMA busy_timeout=5000")
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def open_readonly_connection(self) -> sqlite3.Connection:
        """Abre conexão SQLite somente leitura em autocommit para observadores compartilhados."""
        uri = f"{self.db_path.as_uri()}?mode=ro"
        conn = sqlite3.connect(
            uri,
            uri=True,
            timeout=5.0,
            isolation_level=None,
            check_same_thread=False,
        )
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA query_only=ON")
        conn.execute("PRAGMA busy_timeout=5000")
        return conn

    @contextmanager
    def write_transaction(self) -> Iterator[sqlite3.Connection]:
        """Abre transação de escrita serializada com `BEGIN IMMEDIATE`."""
        conn = sqlite3.connect(str(self.db_path), timeout=5.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        try:
            if not self._wal_configured:
                conn.execute("PRAGMA journal_mode=WAL")
                self._wal_configured = True
            conn.execute("PRAGMA foreign_keys=ON")
            conn.execute("PRAGMA busy_timeout=5000")
            conn.execute("BEGIN IMMEDIATE")
            yield conn
            if conn.in_transaction:
                conn.execute("COMMIT")
        except Exception:
            if conn.in_transaction:
                conn.execute("ROLLBACK")
            raise
        finally:
            conn.close()

    def _open_migration_conn(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path), timeout=10.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout=10000")
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA foreign_keys=ON")
        return conn

    def migrate(self, *, create_pre_upgrade_backup: bool = True) -> list[str]:
        """Aplica migrações SQL com lock inter-processo, checksum e backup pré-upgrade."""
        applied_now: list[str] = []
        sql_files = sorted(self.migrations_dir.glob("*.sql"))
        lock_path = self.db_path.with_suffix(".migrate.lock")

        with _migration_lock(lock_path):
            db_existed = self.db_path.exists() and self.db_path.stat().st_size > 0
            existing: dict[str, str] = {}

            if db_existed:
                conn = self._open_migration_conn()
                try:
                    table_exists = conn.execute(
                        "SELECT 1 FROM sqlite_master "
                        "WHERE type='table' AND name='schema_migrations'"
                    ).fetchone()
                    if table_exists:
                        existing = {
                            row["version"]: row["checksum"]
                            for row in conn.execute(
                                "SELECT version, checksum FROM schema_migrations"
                            ).fetchall()
                        }
                finally:
                    conn.close()

            pending_files: list[tuple[Path, str, str]] = []
            for sql_file in sql_files:
                version = sql_file.name
                checksum = _sql_checksum(sql_file)
                if version in existing:
                    if existing[version] != checksum:
                        raise DestiladorError(
                            ErrorCode.CONFLICT,
                            f"Checksum divergente para a migração já aplicada: {version}.",
                            status_code=409,
                        )
                    continue
                pending_files.append((sql_file, version, checksum))

            # Backup pré-upgrade automático (ADR 0006) quando já existem migrações aplicadas.
            if create_pre_upgrade_backup and db_existed and existing and pending_files:
                self.backup(self.db_path.parent / "pre_upgrade_backups")

            conn = self._open_migration_conn()
            try:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS schema_migrations (
                            version TEXT PRIMARY KEY,
                            checksum TEXT NOT NULL,
                            applied_at TEXT NOT NULL
                        )
                        """
                    )
                    conn.execute("COMMIT")
                except Exception:
                    if conn.in_transaction:
                        conn.execute("ROLLBACK")
                    raise

                for sql_file, version, checksum in pending_files:
                    script = sql_file.read_text(encoding="utf-8")
                    statements = _split_sql_statements(script)
                    disable_fk = any(_is_pragma_foreign_keys_off(stmt) for stmt in statements)
                    if disable_fk:
                        conn.execute("PRAGMA foreign_keys=OFF")
                    try:
                        conn.execute("BEGIN IMMEDIATE")
                        try:
                            already = conn.execute(
                                "SELECT checksum FROM schema_migrations WHERE version = ?",
                                (version,),
                            ).fetchone()
                            if already is not None:
                                if already["checksum"] != checksum:
                                    raise DestiladorError(
                                        ErrorCode.CONFLICT,
                                        f"Checksum divergente para a migração: {version}.",
                                        status_code=409,
                                    )
                                conn.execute("ROLLBACK")
                                continue

                            for stmt in statements:
                                if disable_fk and _is_pragma_foreign_keys(stmt):
                                    continue
                                conn.execute(stmt)
                            if disable_fk:
                                fk_violations = conn.execute("PRAGMA foreign_key_check").fetchall()
                                if fk_violations:
                                    raise DestiladorError(
                                        ErrorCode.CONFLICT,
                                        f"Violação de FK durante migração {version}.",
                                        status_code=409,
                                    )
                            else:
                                conn.execute("PRAGMA foreign_keys=ON")
                            conn.execute(
                                """
                                INSERT INTO schema_migrations (version, checksum, applied_at)
                                VALUES (?, ?, ?)
                                """,
                                (version, checksum, utc_now_iso()),
                            )
                            conn.execute("COMMIT")
                            applied_now.append(version)
                        except Exception:
                            if conn.in_transaction:
                                conn.execute("ROLLBACK")
                            raise
                    finally:
                        if disable_fk:
                            conn.execute("PRAGMA foreign_keys=ON")

                # Seed idempotente das 5 lentes padrão da §5.3
                conn.execute("BEGIN IMMEDIATE")
                try:
                    for lens in _DEFAULT_LENSES:
                        conn.execute(
                            """
                            INSERT OR IGNORE INTO lenses (
                                id, key, title, description, prompt,
                                output_schema_version, version, enabled
                            )
                            VALUES (?, ?, ?, ?, ?, '1.0', 1, 1)
                            """,
                            (
                                new_uuid(),
                                lens["key"],
                                lens["title"],
                                lens["description"],
                                lens["prompt"],
                            ),
                        )
                    conn.execute("COMMIT")
                except Exception:
                    if conn.in_transaction:
                        conn.execute("ROLLBACK")
                    raise
            finally:
                conn.close()

        self._wal_configured = True
        return applied_now

    def applied_migrations(self) -> list[dict[str, str]]:
        """Lista as migrações aplicadas em ordem de versão."""
        with self.connect() as conn:
            table_exists = conn.execute(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='schema_migrations'"
            ).fetchone()
            if not table_exists:
                return []
            rows = conn.execute(
                "SELECT version, checksum, applied_at FROM schema_migrations ORDER BY version ASC"
            ).fetchall()
            return [dict(row) for row in rows]

    def integrity_check(self) -> bool:
        """Executa `PRAGMA integrity_check` e `PRAGMA foreign_key_check` no banco ativo."""
        with self.connect() as conn:
            row = conn.execute("PRAGMA integrity_check").fetchone()
            if not row or str(row[0]).lower() != "ok":
                return False
            fk_rows = conn.execute("PRAGMA foreign_key_check").fetchall()
            return len(fk_rows) == 0

    def backup(self, backup_dir: Path) -> dict[str, object]:
        """Cria backup consistente via SQLite Backup API e manifest JSON sem segredos."""
        target_dir = Path(backup_dir).resolve()
        target_dir.mkdir(parents=True, exist_ok=True)

        backup_id = new_uuid()
        created_at = utc_now_iso()
        filename = f"destilador-backup-{backup_id}.sqlite"
        dest_db = target_dir / filename
        manifest_path = target_dir / f"destilador-backup-{backup_id}.manifest.json"

        with self.connect() as src:
            dst = sqlite3.connect(str(dest_db))
            try:
                src.backup(dst)
            finally:
                dst.close()

        db_sha256 = _sha256_file(dest_db)
        size_bytes = dest_db.stat().st_size

        manifest = {
            "backup_id": backup_id,
            "filename": filename,
            "db_sha256": db_sha256,
            "bytes": size_bytes,
            "created_at": created_at,
        }
        manifest_path.write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )

        return {
            **manifest,
            "backup_path": str(dest_db),
        }

    def list_backups(self, backup_dir: Path) -> list[dict[str, object]]:
        """Lista snapshots de backup válidos ordenados do mais recente ao mais antigo."""
        target_dir = Path(backup_dir).resolve()
        if not target_dir.is_dir():
            return []

        items: list[dict[str, object]] = []
        for manifest_path in target_dir.glob("*.manifest.json"):
            if not manifest_path.is_file():
                continue
            try:
                raw = json.loads(manifest_path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            if not isinstance(raw, dict):
                continue

            filename = Path(str(raw.get("filename") or "")).name
            if not filename or filename != str(raw.get("filename") or ""):
                continue
            snapshot_path = (target_dir / filename).resolve()
            if snapshot_path.parent != target_dir or not snapshot_path.is_file():
                continue

            db_sha256 = raw.get("db_sha256")
            if not isinstance(db_sha256, str) or len(db_sha256.strip()) != 64:
                continue

            raw_bytes = raw.get("bytes")
            size_bytes = (
                int(raw_bytes)
                if isinstance(raw_bytes, int) and not isinstance(raw_bytes, bool)
                else snapshot_path.stat().st_size
            )
            created_at = str(raw.get("created_at") or "")
            backup_id = str(raw.get("backup_id") or "")
            entry: dict[str, object] = {
                "filename": filename,
                "bytes": size_bytes,
                "created_at": created_at,
                "db_sha256": db_sha256,
            }
            if backup_id:
                entry["backup_id"] = backup_id
            items.append(entry)

        items.sort(
            key=lambda item: (str(item.get("created_at") or ""), str(item.get("filename") or "")),
            reverse=True,
        )
        return items

    def restore_from_staging(
        self, backup_file: Path, expected_sha256: str | None = None
    ) -> dict[str, object]:
        """Valida e migra backup em staging, revoga sessões e restaura via Online Backup API."""
        src_path = Path(backup_file).resolve()
        if not src_path.is_file():
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Arquivo de backup não encontrado.",
                status_code=422,
            )
        if src_path.stat().st_size == 0:
            raise DestiladorError(
                ErrorCode.BACKUP_CORRUPT,
                "Arquivo de backup vazio (0 bytes).",
                status_code=422,
            )

        resolved_sha256 = expected_sha256
        if resolved_sha256 is None:
            resolved_sha256 = _find_sibling_manifest_sha256(src_path)

        with tempfile.TemporaryDirectory(dir=self.db_path.parent) as staging_dir:
            staged_db = Path(staging_dir) / "restore.sqlite"
            shutil.copy2(src_path, staged_db)

            actual_sha256 = _sha256_file(staged_db)
            if resolved_sha256 and actual_sha256.lower() != resolved_sha256.lower():
                raise DestiladorError(
                    ErrorCode.BACKUP_CORRUPT,
                    "Checksum SHA-256 do backup não confere com o esperado.",
                    status_code=422,
                )

            _verify_sqlite_file(staged_db)

            # Aplica migrações pendentes e seed de lentes em staging sem gerar backup aninhado.
            staged_database = Database(staged_db, migrations_dir=self.migrations_dir)
            staged_database.migrate(create_pre_upgrade_backup=False)
            _verify_sqlite_file(staged_db)

            restored_at = utc_now_iso()
            # M5: revoga todas as sessões no banco em staging antes de copiar ao banco ativo.
            _revoke_all_sessions(staged_db, revoked_at=restored_at)

            lock_path = self.db_path.with_suffix(".migrate.lock")
            with _migration_lock(lock_path):
                _restore_via_backup_api(staged_db, self.db_path)

            self._wal_configured = True
            integrity_ok = self.integrity_check()
            if not integrity_ok:
                raise DestiladorError(
                    ErrorCode.BACKUP_CORRUPT,
                    "Banco restaurado falhou na verificação de integridade pós-restore.",
                    status_code=422,
                )
            return {
                "restored": True,
                "integrity_check": "ok",
                "db_sha256": actual_sha256,
                "bytes": self.db_path.stat().st_size,
                "restored_at": restored_at,
            }
