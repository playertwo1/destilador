"""Repositórios SQLite do Destilador."""

import hashlib
import json
import secrets
import sqlite3
from datetime import UTC, datetime, timedelta
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.proof import format_ms_range
from packages.storage.db import _DEFAULT_LENSES, Database, chunked

_DEFAULT_LENS_KEYS: frozenset[str] = frozenset(lens["key"] for lens in _DEFAULT_LENSES)

_DEFAULT_SETTINGS: dict[str, Any] = {
    "default_language": "pt-BR",
    "provider_profile": "local_ollama",
    "asr_model": "small",
    "max_upload_bytes": 2 * 1024 * 1024 * 1024,
    "max_duration_minutes": 180,
    "remote_enabled": False,
    "integrations_enabled": False,
    "export_markdown_preset": "default",
    "export_include_frontmatter": False,
    "export_filename_pattern": "title_slug",
    "youtube_preferred_languages": ["pt-BR", "pt", "en"],
}

_FORBIDDEN_SECRET_KEYS = frozenset(
    {
        "api_key",
        "apikey",
        "token",
        "access_token",
        "refresh_token",
        "secret",
        "client_secret",
        "password",
        "passwd",
        "private_key",
        "credential",
    }
)


def _hash_secret(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def _parse_iso(ts: str) -> datetime:
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def _future_iso(seconds: int) -> str:
    return (datetime.now(UTC) + timedelta(seconds=seconds)).isoformat().replace("+00:00", "Z")


class SessionRepository:
    """Gerencia sessões locais e códigos temporários de pareamento usando apenas hashes."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def _insert_session(
        self,
        conn: sqlite3.Connection,
        *,
        label: str,
        ttl_seconds: int = 86400,
    ) -> dict[str, Any]:
        session_id = new_uuid()
        token = secrets.token_urlsafe(32)
        token_hash = _hash_secret(token)
        created_at = utc_now_iso()
        expires_at = _future_iso(ttl_seconds)

        conn.execute(
            """
            INSERT INTO auth_sessions
                (id, label, token_hash, created_at, expires_at, revoked_at)
            VALUES (?, ?, ?, ?, ?, NULL)
            """,
            (session_id, label, token_hash, created_at, expires_at),
        )

        return {
            "id": session_id,
            "label": label,
            "token": token,
            "created_at": created_at,
            "expires_at": expires_at,
            "revoked_at": None,
        }

    def create_session(self, label: str, ttl_seconds: int = 86400) -> dict[str, Any]:
        with self.db.connect() as conn:
            return self._insert_session(conn, label=label, ttl_seconds=ttl_seconds)

    def verify_token(self, token: str) -> dict[str, Any] | None:
        if not token:
            return None
        token_hash = _hash_secret(token)
        now = datetime.now(UTC)

        with self.db.connect() as conn:
            row = conn.execute(
                """
                SELECT id, label, created_at, expires_at, revoked_at
                FROM auth_sessions
                WHERE token_hash = ?
                """,
                (token_hash,),
            ).fetchone()

        if row is None:
            return None
        if row["revoked_at"] is not None:
            return None
        if _parse_iso(row["expires_at"]) <= now:
            return None
        return dict(row)

    def revoke_session(self, session_id: str) -> bool:
        revoked_at = utc_now_iso()
        with self.db.connect() as conn:
            cur = conn.execute(
                """
                UPDATE auth_sessions
                SET revoked_at = ?
                WHERE id = ? AND revoked_at IS NULL
                """,
                (revoked_at, session_id),
            )
            return cur.rowcount > 0

    def list_sessions(self) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT id, label, created_at, expires_at, revoked_at
                FROM auth_sessions
                ORDER BY created_at DESC
                """
            ).fetchall()
            return [dict(row) for row in rows]

    def create_pairing_code(self, ttl_seconds: int = 300) -> dict[str, str]:
        pairing_id = new_uuid()
        code = f"{secrets.randbelow(1_000_000):06d}"
        code_hash = _hash_secret(code)
        created_at = utc_now_iso()
        expires_at = _future_iso(ttl_seconds)

        with self.db.connect() as conn:
            conn.execute(
                """
                INSERT INTO pairing_codes (id, code_hash, expires_at, used_at, created_at)
                VALUES (?, ?, ?, NULL, ?)
                """,
                (pairing_id, code_hash, expires_at, created_at),
            )

        return {"code": code, "expires_at": expires_at}

    def exchange_pairing_code(self, code: str, device_name: str) -> dict[str, Any] | None:
        if not code or not device_name:
            return None
        code_hash = _hash_secret(code)
        now = datetime.now(UTC)
        used_at = now.isoformat().replace("+00:00", "Z")

        with self.db.write_transaction() as conn:
            row = conn.execute(
                """
                SELECT id, expires_at, used_at
                FROM pairing_codes
                WHERE code_hash = ?
                """,
                (code_hash,),
            ).fetchone()
            if row is None or row["used_at"] is not None:
                return None
            if _parse_iso(row["expires_at"]) <= now:
                return None
            cur = conn.execute(
                """
                UPDATE pairing_codes
                SET used_at = ?
                WHERE id = ? AND used_at IS NULL
                """,
                (used_at, row["id"]),
            )
            if cur.rowcount != 1:
                return None
            return self._insert_session(conn, label=device_name)


class SettingsRepository:
    """Persiste configurações não secretas em `app_settings`."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def get_settings(self) -> dict[str, Any]:
        result: dict[str, Any] = dict(_DEFAULT_SETTINGS)
        latest_updated: str | None = None

        with self.db.connect() as conn:
            rows = conn.execute(
                "SELECT key, value_json, updated_at FROM app_settings ORDER BY key ASC"
            ).fetchall()

        for row in rows:
            result[row["key"]] = json.loads(row["value_json"])
            if latest_updated is None or row["updated_at"] > latest_updated:
                latest_updated = row["updated_at"]

        result["updated_at"] = latest_updated
        return result

    def patch_settings(self, updates: dict[str, Any]) -> dict[str, Any]:
        for key in updates:
            lowered = key.lower()
            if lowered in _FORBIDDEN_SECRET_KEYS or any(
                part in lowered for part in ("api_key", "token", "secret", "password")
            ):
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    f"A chave '{key}' não pode ser armazenada no SQLite.",
                    status_code=400,
                )

        now = utc_now_iso()
        with self.db.connect() as conn:
            for key, value in updates.items():
                conn.execute(
                    """
                    INSERT INTO app_settings (key, value_json, updated_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        value_json = excluded.value_json,
                        updated_at = excluded.updated_at
                    """,
                    (key, json.dumps(value, ensure_ascii=False), now),
                )

        return self.get_settings()


class LensRepository:
    """Gerencia lentes padrão e personalizadas."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def seed_default_lenses(self) -> int:
        inserted = 0
        with self.db.connect() as conn:
            for lens in _DEFAULT_LENSES:
                cur = conn.execute(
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
                inserted += cur.rowcount
        return inserted

    @staticmethod
    def _is_custom_key(key: str) -> bool:
        return key.strip().lower() not in _DEFAULT_LENS_KEYS

    def list_lenses(self, *, include_disabled: bool = False) -> list[dict[str, Any]]:
        where_clause = "" if include_disabled else "WHERE enabled = 1"
        with self.db.connect() as conn:
            rows = conn.execute(
                f"""
                SELECT id, key, title, description, prompt, output_schema_version, version, enabled
                FROM lenses
                {where_clause}
                ORDER BY key ASC, version DESC
                """
            ).fetchall()
            return [
                {
                    **dict(row),
                    "enabled": bool(row["enabled"]),
                    "is_custom": self._is_custom_key(str(row["key"])),
                }
                for row in rows
            ]

    def create_custom_lens(
        self,
        key: str,
        title: str,
        description: str,
        prompt: str,
        output_schema_version: str = "1.0",
    ) -> dict[str, Any]:
        if key.strip().lower() in _DEFAULT_LENS_KEYS:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"A chave '{key}' é reservada para uma lente nativa e não pode ser sobrescrita.",
                status_code=409,
            )

        lens_id = new_uuid()
        with self.db.write_transaction() as conn:
            row = conn.execute(
                "SELECT COALESCE(MAX(version), 0) AS max_ver FROM lenses WHERE key = ?",
                (key,),
            ).fetchone()
            next_version = int(row["max_ver"]) + 1
            conn.execute(
                "UPDATE lenses SET enabled = 0 WHERE key = ? AND enabled = 1",
                (key,),
            )
            conn.execute(
                """
                INSERT INTO lenses
                    (id, key, title, description, prompt, output_schema_version, version, enabled)
                VALUES (?, ?, ?, ?, ?, ?, ?, 1)
                """,
                (lens_id, key, title, description, prompt, output_schema_version, next_version),
            )

        return {
            "id": lens_id,
            "key": key,
            "title": title,
            "description": description,
            "prompt": prompt,
            "output_schema_version": output_schema_version,
            "version": next_version,
            "enabled": True,
            "is_custom": True,
        }

    def update_custom_lens(
        self,
        lens_id: str,
        *,
        title: str,
        description: str,
        prompt: str,
    ) -> dict[str, Any]:
        clean_title = title.strip()
        clean_description = description.strip()
        if not clean_title or not clean_description:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Título e descrição da lente não podem ser vazios.",
                status_code=422,
            )

        with self.db.write_transaction() as conn:
            row = conn.execute(
                """
                SELECT id, key, title, description, prompt, output_schema_version, version, enabled
                FROM lenses
                WHERE id = ?
                """,
                (lens_id,),
            ).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Lente não encontrada: {lens_id}.",
                    status_code=404,
                )

            key = str(row["key"])
            if not self._is_custom_key(key):
                raise DestiladorError(
                    ErrorCode.CONFLICT,
                    "Lentes nativas não podem ser editadas.",
                    status_code=409,
                )

            referenced = conn.execute(
                "SELECT 1 FROM runs WHERE lens_id = ? LIMIT 1",
                (lens_id,),
            ).fetchone()

            if referenced is None:
                conn.execute(
                    """
                    UPDATE lenses
                    SET title = ?, description = ?, prompt = ?
                    WHERE id = ?
                    """,
                    (clean_title, clean_description, prompt, lens_id),
                )
                return {
                    "id": str(row["id"]),
                    "key": key,
                    "title": clean_title,
                    "description": clean_description,
                    "prompt": prompt,
                    "output_schema_version": str(row["output_schema_version"]),
                    "version": int(row["version"]),
                    "enabled": bool(row["enabled"]),
                    "is_custom": True,
                }

            conn.execute("UPDATE lenses SET enabled = 0 WHERE id = ?", (lens_id,))
            max_row = conn.execute(
                "SELECT COALESCE(MAX(version), 0) AS max_ver FROM lenses WHERE key = ?",
                (key,),
            ).fetchone()
            next_version = int(max_row["max_ver"]) + 1
            new_id = new_uuid()
            output_schema_version = str(row["output_schema_version"])
            conn.execute(
                """
                INSERT INTO lenses
                    (id, key, title, description, prompt, output_schema_version, version, enabled)
                VALUES (?, ?, ?, ?, ?, ?, ?, 1)
                """,
                (
                    new_id,
                    key,
                    clean_title,
                    clean_description,
                    prompt,
                    output_schema_version,
                    next_version,
                ),
            )
            return {
                "id": new_id,
                "key": key,
                "title": clean_title,
                "description": clean_description,
                "prompt": prompt,
                "output_schema_version": output_schema_version,
                "version": next_version,
                "enabled": True,
                "is_custom": True,
            }

    def delete_custom_lens(self, lens_id: str) -> dict[str, Any]:
        with self.db.write_transaction() as conn:
            row = conn.execute(
                "SELECT id, key FROM lenses WHERE id = ?",
                (lens_id,),
            ).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Lente não encontrada: {lens_id}.",
                    status_code=404,
                )

            key = str(row["key"])
            if not self._is_custom_key(key):
                raise DestiladorError(
                    ErrorCode.CONFLICT,
                    "Lentes nativas não podem ser excluídas.",
                    status_code=409,
                )

            referenced = conn.execute(
                "SELECT 1 FROM runs WHERE lens_id = ? LIMIT 1",
                (lens_id,),
            ).fetchone()
            if referenced is None:
                conn.execute("DELETE FROM lenses WHERE id = ?", (lens_id,))
            else:
                conn.execute("UPDATE lenses SET enabled = 0 WHERE id = ?", (lens_id,))

        return {"id": lens_id, "deleted": True}


_ACTIVE_JOB_STATES: tuple[str, ...] = (
    "queued",
    "ingesting",
    "transcribing",
    "segmenting",
    "extracting",
    "indexing",
)


class SourceRepository:
    """CRUD e listagem paginada de fontes."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def _enrich_sources(self, conn: Any, rows: list[Any]) -> list[dict[str, Any]]:
        if not rows:
            return []

        source_ids = [row["id"] for row in rows]
        placeholders = ",".join("?" for _ in source_ids)

        job_rows = conn.execute(
            f"""
            SELECT j.id, j.source_id, j.state, j.work_done, j.work_total
            FROM jobs j
            WHERE j.source_id IN ({placeholders})
            ORDER BY j.created_at DESC, j.rowid DESC
            """,
            source_ids,
        ).fetchall()
        latest_jobs: dict[str, Any] = {}
        for job_row in job_rows:
            sid = job_row["source_id"]
            if sid not in latest_jobs:
                latest_jobs[sid] = job_row

        insight_rows = conn.execute(
            f"""
            SELECT r.source_id, COUNT(*) AS cnt
            FROM insights i
            JOIN runs r ON r.id = i.run_id
            WHERE r.source_id IN ({placeholders}) AND i.status = 'valid'
            GROUP BY r.source_id
            """,
            source_ids,
        ).fetchall()
        insights_map = {row["source_id"]: int(row["cnt"]) for row in insight_rows}

        collections_map: dict[str, list[dict[str, str]]] = {}
        collection_rows = conn.execute(
            f"""
            SELECT cs.source_id, c.id, c.name
            FROM collection_sources cs
            JOIN collections c ON c.id = cs.collection_id
            WHERE cs.source_id IN ({placeholders})
            ORDER BY c.name COLLATE NOCASE ASC, c.id ASC
            """,
            source_ids,
        ).fetchall()
        for c_row in collection_rows:
            collections_map.setdefault(str(c_row["source_id"]), []).append(
                {"id": str(c_row["id"]), "name": str(c_row["name"])}
            )

        tags_map: dict[str, list[dict[str, str]]] = {}
        tag_rows = conn.execute(
            f"""
            SELECT st.source_id, t.id, t.name
            FROM source_tags st
            JOIN tags t ON t.id = st.tag_id
            WHERE st.source_id IN ({placeholders})
            ORDER BY t.name COLLATE NOCASE ASC, t.id ASC
            """,
            source_ids,
        ).fetchall()
        for t_row in tag_rows:
            tags_map.setdefault(str(t_row["source_id"]), []).append(
                {"id": str(t_row["id"]), "name": str(t_row["name"])}
            )

        enriched: list[dict[str, Any]] = []
        for row in rows:
            item = dict(row)
            sid = item["id"]
            job = latest_jobs.get(sid)
            if job is None:
                item["status"] = "ready"
                item["active_job_id"] = None
                item["progress"] = None
            else:
                raw_state = job["state"]
                item["status"] = "ready" if raw_state == "succeeded" else raw_state
                item["active_job_id"] = str(job["id"]) if raw_state in _ACTIVE_JOB_STATES else None
                work_total = job["work_total"]
                if raw_state in _ACTIVE_JOB_STATES and work_total is not None and work_total > 0:
                    item["progress"] = round(job["work_done"] / work_total, 4)
                else:
                    item["progress"] = None
            item["insights_count"] = insights_map.get(sid, 0)
            item["collections"] = collections_map.get(sid, [])
            item["tags"] = tags_map.get(sid, [])
            enriched.append(item)
        return enriched

    def create_source(
        self,
        kind: str,
        title: str,
        permission_basis: str,
        canonical_url: str | None = None,
        external_id: str | None = None,
        duration_ms: int | None = None,
        language: str = "pt-BR",
        source_id: str | None = None,
    ) -> dict[str, Any]:
        sid = source_id or new_uuid()
        created_at = utc_now_iso()
        with self.db.connect() as conn:
            conn.execute(
                """
                INSERT INTO sources
                    (id, kind, canonical_url, external_id, title, duration_ms, language,
                     permission_basis, created_at, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
                """,
                (
                    sid,
                    kind,
                    canonical_url,
                    external_id,
                    title,
                    duration_ms,
                    language,
                    permission_basis,
                    created_at,
                ),
            )
            conn.execute(
                """
                INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                VALUES ('source', ?, ?, ?, ?)
                """,
                (sid, sid, title, ""),
            )
        return {
            "id": sid,
            "kind": kind,
            "canonical_url": canonical_url,
            "external_id": external_id,
            "title": title,
            "duration_ms": duration_ms,
            "language": language,
            "permission_basis": permission_basis,
            "created_at": created_at,
            "deleted_at": None,
        }

    def get_source(self, source_id: str, include_deleted: bool = False) -> dict[str, Any] | None:
        query = (
            "SELECT id, kind, canonical_url, external_id, title, duration_ms, language, "
            "permission_basis, created_at, deleted_at FROM sources WHERE id = ?"
        )
        if not include_deleted:
            query += " AND deleted_at IS NULL"
        with self.db.connect() as conn:
            row = conn.execute(query, (source_id,)).fetchone()
            if row is None:
                return None
            return self._enrich_sources(conn, [row])[0]

    def list_sources(
        self,
        limit: int = 20,
        cursor: str | None = None,
        status: str | None = None,
        q: str | None = None,
        language: str | None = None,
        lens: str | None = None,
        collection_id: str | None = None,
        tag: str | None = None,
    ) -> dict[str, Any]:
        safe_limit = max(1, min(limit, 100))
        clauses = ["s.deleted_at IS NULL"]
        params: list[Any] = []

        if language:
            lang_lower = language.strip().lower()
            clauses.append("(LOWER(s.language) = ? OR LOWER(s.language) LIKE ?)")
            params.extend([lang_lower, f"{lang_lower}-%"])
        if q:
            clauses.append("s.title LIKE ?")
            params.append(f"%{q}%")
        if status:
            latest_job_state_sql = (
                "(SELECT j.state FROM jobs j WHERE j.source_id = s.id "
                "ORDER BY j.created_at DESC, j.rowid DESC LIMIT 1)"
            )
            if status == "processing":
                placeholders = ",".join("?" for _ in _ACTIVE_JOB_STATES)
                clauses.append(f"{latest_job_state_sql} IN ({placeholders})")
                params.extend(_ACTIVE_JOB_STATES)
            elif status == "ready":
                clauses.append(f"COALESCE({latest_job_state_sql}, 'succeeded') = 'succeeded'")
            else:
                clauses.append(f"{latest_job_state_sql} = ?")
                params.append(status)
        if lens:
            clauses.append(
                "EXISTS (SELECT 1 FROM runs r JOIN lenses l ON l.id = r.lens_id "
                "WHERE r.source_id = s.id AND (l.key = ? OR l.id = ?))"
            )
            params.extend([lens, lens])
        clean_collection_id = collection_id.strip() if isinstance(collection_id, str) else ""
        if clean_collection_id:
            clauses.append(
                "EXISTS (SELECT 1 FROM collection_sources cs "
                "WHERE cs.source_id = s.id AND cs.collection_id = ?)"
            )
            params.append(clean_collection_id)
        clean_tag = tag.strip() if isinstance(tag, str) else ""
        if clean_tag:
            clauses.append(
                "EXISTS (SELECT 1 FROM source_tags st JOIN tags t ON t.id = st.tag_id "
                "WHERE st.source_id = s.id AND (t.id = ? OR LOWER(t.name) = LOWER(?)))"
            )
            params.extend([clean_tag, clean_tag])
        if cursor:
            if "|" in cursor:
                cursor_created_at, cursor_id = cursor.rsplit("|", 1)
                if not cursor_created_at or not cursor_id:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Cursor de paginação inválido.",
                        status_code=400,
                    )
                clauses.append("(s.created_at < ? OR (s.created_at = ? AND s.id < ?))")
                params.extend([cursor_created_at, cursor_created_at, cursor_id])
            else:
                clauses.append("s.created_at < ?")
                params.append(cursor)

        where_sql = " AND ".join(clauses)
        sql = (
            "SELECT s.id, s.kind, s.canonical_url, s.external_id, s.title, s.duration_ms, "
            "s.language, s.permission_basis, s.created_at, s.deleted_at "
            f"FROM sources s WHERE {where_sql} "
            "ORDER BY s.created_at DESC, s.id DESC LIMIT ?"
        )
        params.append(safe_limit + 1)

        with self.db.connect() as conn:
            rows = conn.execute(sql, params).fetchall()
            items = self._enrich_sources(conn, rows[:safe_limit])

        next_cursor = (
            f"{items[-1]['created_at']}|{items[-1]['id']}"
            if len(rows) > safe_limit and items
            else None
        )
        return {"items": items, "next_cursor": next_cursor}

    def soft_delete_source(self, source_id: str) -> bool:
        deleted_at = utc_now_iso()
        with self.db.connect() as conn:
            cur = conn.execute(
                "UPDATE sources SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL",
                (deleted_at, source_id),
            )
            if cur.rowcount > 0:
                conn.execute("DELETE FROM search_fts WHERE source_id = ?", (source_id,))
                conn.execute("DELETE FROM collection_sources WHERE source_id = ?", (source_id,))
                conn.execute("DELETE FROM source_tags WHERE source_id = ?", (source_id,))
                return True
            return False


class NoteRepository:
    """CRUD de notas pessoais vinculadas a fontes e opcionalmente insights."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def create_note(
        self, source_id: str, note: str, insight_id: str | None = None
    ) -> dict[str, Any]:
        note_id = new_uuid()
        created_at = utc_now_iso()
        with self.db.connect() as conn:
            conn.execute(
                """
                INSERT INTO user_notes (id, source_id, insight_id, note, created_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                (note_id, source_id, insight_id, note, created_at),
            )
        return {
            "id": note_id,
            "source_id": source_id,
            "insight_id": insight_id,
            "note": note,
            "created_at": created_at,
        }

    def list_notes(self, source_id: str) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT id, source_id, insight_id, note, created_at
                FROM user_notes
                WHERE source_id = ?
                ORDER BY created_at ASC
                """,
                (source_id,),
            ).fetchall()
            return [dict(row) for row in rows]

    def delete_note(self, note_id: str) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute("DELETE FROM user_notes WHERE id = ?", (note_id,))
            return cur.rowcount > 0


class HighlightRepository:
    """CRUD de destaques manuais ancorados em segmentos com indexação FTS5."""

    def __init__(self, db: Database) -> None:
        self.db = db

    @staticmethod
    def _row_to_dict(row: Any) -> dict[str, Any]:
        start_ms = int(row["start_ms"])
        end_ms = int(row["end_ms"])
        keys = row.keys()
        source_title = (
            str(row["source_title"])
            if "source_title" in keys and row["source_title"] is not None
            else None
        )
        review_status = (
            str(row["review_status"])
            if "review_status" in keys and row["review_status"] is not None
            else "active"
        )
        review_count = (
            int(row["review_count"])
            if "review_count" in keys and row["review_count"] is not None
            else 0
        )
        last_reviewed_at = (
            str(row["last_reviewed_at"])
            if "last_reviewed_at" in keys and row["last_reviewed_at"] is not None
            else None
        )
        next_review_at = (
            str(row["next_review_at"])
            if "next_review_at" in keys and row["next_review_at"] is not None
            else None
        )
        return {
            "id": str(row["id"]),
            "source_id": str(row["source_id"]),
            "source_title": source_title,
            "transcript_id": str(row["transcript_id"]),
            "segment_id": str(row["segment_id"]),
            "start_ms": start_ms,
            "end_ms": end_ms,
            "formatted_range": format_ms_range(start_ms, end_ms),
            "quote": str(row["quote"]),
            "note": str(row["note"]) if row["note"] is not None else None,
            "review_status": review_status,
            "review_count": review_count,
            "last_reviewed_at": last_reviewed_at,
            "next_review_at": next_review_at,
            "created_at": str(row["created_at"]),
        }

    def create_highlight(
        self,
        source_id: str,
        segment_id: str,
        *,
        note: str | None = None,
        quote: str | None = None,
    ) -> dict[str, Any]:
        clean_segment_id = segment_id.strip()
        clean_note = note.strip() if isinstance(note, str) and note.strip() else None

        with self.db.connect() as conn:
            source_row = conn.execute(
                "SELECT id FROM sources WHERE id = ? AND deleted_at IS NULL",
                (source_id,),
            ).fetchone()
            if source_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Fonte não encontrada.",
                    status_code=404,
                )

            seg_row = conn.execute(
                """
                SELECT s.id, s.transcript_id, s.start_ms, s.end_ms, s.text
                FROM segments s
                JOIN transcripts t ON t.id = s.transcript_id
                WHERE s.id = ? AND t.source_id = ?
                """,
                (clean_segment_id, source_id),
            ).fetchone()
            if seg_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Segmento não encontrado para esta fonte.",
                    status_code=404,
                )

            transcript_id = str(seg_row["transcript_id"])
            start_ms = int(seg_row["start_ms"])
            end_ms = int(seg_row["end_ms"])
            canonical_text = str(seg_row["text"]).strip()
            resolved_quote = (
                quote.strip() if isinstance(quote, str) and quote.strip() else canonical_text
            )
            highlight_id = new_uuid()
            created_at = utc_now_iso()

            conn.execute(
                """
                INSERT INTO transcript_highlights (
                    id, source_id, transcript_id, segment_id,
                    start_ms, end_ms, quote, note, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    highlight_id,
                    source_id,
                    transcript_id,
                    clean_segment_id,
                    start_ms,
                    end_ms,
                    resolved_quote,
                    clean_note,
                    created_at,
                ),
            )

            fts_body = f"{resolved_quote}\n{clean_note}" if clean_note else resolved_quote
            conn.execute(
                """
                INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                VALUES ('highlight', ?, ?, ?, ?)
                """,
                (highlight_id, source_id, resolved_quote, fts_body),
            )

        return {
            "id": highlight_id,
            "source_id": source_id,
            "transcript_id": transcript_id,
            "segment_id": clean_segment_id,
            "start_ms": start_ms,
            "end_ms": end_ms,
            "formatted_range": format_ms_range(start_ms, end_ms),
            "quote": resolved_quote,
            "note": clean_note,
            "created_at": created_at,
        }

    def list_highlights(self, source_id: str) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT
                    h.id, h.source_id, s.title AS source_title,
                    h.transcript_id, h.segment_id,
                    h.start_ms, h.end_ms, h.quote, h.note,
                    h.review_status, h.review_count, h.last_reviewed_at, h.next_review_at,
                    h.created_at
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE h.source_id = ? AND s.deleted_at IS NULL
                ORDER BY h.start_ms ASC, h.created_at ASC
                """,
                (source_id,),
            ).fetchall()
            return [self._row_to_dict(row) for row in rows]

    def _build_scope_where(
        self,
        conn: sqlite3.Connection,
        *,
        source_id: str | None = None,
        collection_id: str | None = None,
        tag_ids: list[str] | None = None,
        review_status: str | None = None,
    ) -> tuple[str, list[Any]] | None:
        """Build SQL WHERE clauses and params matching resolve_group_scope semantics.

        Returns None when the requested scope is guaranteed empty (e.g. unknown tags).
        """
        clauses = ["s.deleted_at IS NULL"]
        params: list[Any] = []

        clean_source_id = source_id.strip() if isinstance(source_id, str) else ""
        if clean_source_id:
            clauses.append("h.source_id = ?")
            params.append(clean_source_id)

        clean_collection_id = collection_id.strip() if isinstance(collection_id, str) else ""
        if clean_collection_id:
            clauses.append(
                "EXISTS ("
                "SELECT 1 FROM collection_sources cs "
                "WHERE cs.collection_id = ? AND cs.source_id = h.source_id"
                ")"
            )
            params.append(clean_collection_id)

        cleaned_tag_ids = _dedupe_non_empty(tag_ids)
        if cleaned_tag_ids:
            matched_tag_ids: list[str] = []
            seen_tags: set[str] = set()
            for tag_chunk in chunked(cleaned_tag_ids, 250):
                lowered_chunk = [t.lower() for t in tag_chunk]
                placeholders = ",".join("?" for _ in tag_chunk)
                tag_rows = conn.execute(
                    f"""
                    SELECT id
                    FROM tags
                    WHERE id IN ({placeholders}) OR LOWER(name) IN ({placeholders})
                    """,
                    [*tag_chunk, *lowered_chunk],
                ).fetchall()
                for row in tag_rows:
                    tid = str(row["id"])
                    if tid not in seen_tags:
                        seen_tags.add(tid)
                        matched_tag_ids.append(tid)
            if not matched_tag_ids:
                return None

            tag_or_parts: list[str] = []
            for tid_chunk in chunked(matched_tag_ids):
                tag_placeholders = ",".join("?" for _ in tid_chunk)
                tag_or_parts.append(f"st.tag_id IN ({tag_placeholders})")
                params.extend(tid_chunk)
            clauses.append(
                "EXISTS ("
                "SELECT 1 FROM source_tags st "
                f"WHERE st.source_id = h.source_id AND ({' OR '.join(tag_or_parts)})"
                ")"
            )

        if review_status is not None and review_status.strip():
            clean_status = review_status.strip().lower()
            if clean_status not in ("active", "mastered", "archived"):
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    f"Status de revisão inválido: {review_status}.",
                    status_code=422,
                )
            clauses.append("h.review_status = ?")
            params.append(clean_status)

        return " AND ".join(clauses), params

    def list_all_highlights(
        self,
        *,
        source_id: str | None = None,
        collection_id: str | None = None,
        tag_ids: list[str] | None = None,
        review_status: str | None = None,
        limit: int = 50,
        offset: int = 0,
    ) -> dict[str, Any]:
        capped_limit = max(1, min(int(limit), 200))
        safe_offset = max(0, int(offset))

        with self.db.connect() as conn:
            built = self._build_scope_where(
                conn,
                source_id=source_id,
                collection_id=collection_id,
                tag_ids=tag_ids,
                review_status=review_status,
            )
            if built is None:
                return {
                    "items": [],
                    "total": 0,
                    "limit": capped_limit,
                    "offset": safe_offset,
                    "has_more": False,
                }
            where_sql, params = built
            total_row = conn.execute(
                f"""
                SELECT COUNT(*) AS cnt
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE {where_sql}
                """,
                params,
            ).fetchone()
            total = int(total_row["cnt"]) if total_row is not None else 0
            rows = conn.execute(
                f"""
                SELECT
                    h.id, h.source_id, s.title AS source_title,
                    h.transcript_id, h.segment_id,
                    h.start_ms, h.end_ms, h.quote, h.note,
                    h.review_status, h.review_count, h.last_reviewed_at, h.next_review_at,
                    h.created_at
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE {where_sql}
                ORDER BY h.created_at DESC, h.id ASC
                LIMIT ? OFFSET ?
                """,
                [*params, capped_limit, safe_offset],
            ).fetchall()
            items = [self._row_to_dict(row) for row in rows]

        return {
            "items": items,
            "total": total,
            "limit": capped_limit,
            "offset": safe_offset,
            "has_more": (safe_offset + len(items)) < total,
        }

    def list_review_queue(
        self,
        *,
        limit: int = 5,
        collection_id: str | None = None,
        tag_ids: list[str] | None = None,
    ) -> list[dict[str, Any]]:
        capped_limit = max(1, min(int(limit), 50))
        now_iso = utc_now_iso()

        with self.db.connect() as conn:
            built = self._build_scope_where(
                conn,
                collection_id=collection_id,
                tag_ids=tag_ids,
            )
            if built is None:
                return []
            where_sql, params = built
            rows = conn.execute(
                f"""
                SELECT
                    h.id, h.source_id, s.title AS source_title,
                    h.transcript_id, h.segment_id,
                    h.start_ms, h.end_ms, h.quote, h.note,
                    h.review_status, h.review_count, h.last_reviewed_at, h.next_review_at,
                    h.created_at
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE {where_sql}
                  AND h.review_status = 'active'
                  AND (h.next_review_at IS NULL OR h.next_review_at <= ?)
                ORDER BY
                    CASE WHEN h.last_reviewed_at IS NULL THEN 0 ELSE 1 END ASC,
                    COALESCE(h.next_review_at, h.created_at) ASC,
                    h.created_at ASC,
                    h.id ASC
                LIMIT ?
                """,
                [*params, now_iso, capped_limit],
            ).fetchall()
            return [self._row_to_dict(row) for row in rows]

    def update_highlight_note(
        self,
        highlight_id: str,
        note: str | None,
    ) -> dict[str, Any]:
        clean_note = note.strip() if isinstance(note, str) and note.strip() else None

        with self.db.write_transaction() as conn:
            row = conn.execute(
                """
                SELECT h.id, h.source_id, h.quote
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE h.id = ? AND s.deleted_at IS NULL
                """,
                (highlight_id,),
            ).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Destaque não encontrado.",
                    status_code=404,
                )

            conn.execute(
                """
                UPDATE transcript_highlights
                SET note = ?
                WHERE id = ?
                """,
                (clean_note, highlight_id),
            )

            resolved_quote = str(row["quote"])
            source_id = str(row["source_id"])
            fts_body = f"{resolved_quote}\n{clean_note}" if clean_note else resolved_quote
            conn.execute(
                "DELETE FROM search_fts WHERE entity_type = 'highlight' AND entity_id = ?",
                (highlight_id,),
            )
            conn.execute(
                """
                INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                VALUES ('highlight', ?, ?, ?, ?)
                """,
                (highlight_id, source_id, resolved_quote, fts_body),
            )

            updated = conn.execute(
                """
                SELECT
                    h.id, h.source_id, s.title AS source_title,
                    h.transcript_id, h.segment_id,
                    h.start_ms, h.end_ms, h.quote, h.note,
                    h.review_status, h.review_count, h.last_reviewed_at, h.next_review_at,
                    h.created_at
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE h.id = ?
                """,
                (highlight_id,),
            ).fetchone()
            assert updated is not None
            return self._row_to_dict(updated)

    def record_highlight_review(
        self,
        highlight_id: str,
        action: str,
    ) -> dict[str, Any]:
        clean_action = action.strip().lower()
        if clean_action not in ("keep", "mastered", "archive"):
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"Ação de revisão inválida: {action}.",
                status_code=422,
            )

        now = datetime.now(UTC)
        now_iso = now.isoformat().replace("+00:00", "Z")
        step_days = (1, 3, 7, 14, 30)

        with self.db.write_transaction() as conn:
            row = conn.execute(
                """
                SELECT h.id, h.review_count
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE h.id = ? AND s.deleted_at IS NULL
                """,
                (highlight_id,),
            ).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Destaque não encontrado.",
                    status_code=404,
                )

            next_count = int(row["review_count"] or 0) + 1
            if clean_action == "keep":
                new_status = "active"
                interval_days = step_days[min(next_count - 1, len(step_days) - 1)]
                next_review_at: str | None = (
                    (now + timedelta(days=interval_days)).isoformat().replace("+00:00", "Z")
                )
            elif clean_action == "mastered":
                new_status = "mastered"
                next_review_at = None
            else:
                new_status = "archived"
                next_review_at = None

            conn.execute(
                """
                UPDATE transcript_highlights
                SET review_status = ?,
                    review_count = ?,
                    last_reviewed_at = ?,
                    next_review_at = ?
                WHERE id = ?
                """,
                (new_status, next_count, now_iso, next_review_at, highlight_id),
            )
            updated = conn.execute(
                """
                SELECT
                    h.id, h.source_id, s.title AS source_title,
                    h.transcript_id, h.segment_id,
                    h.start_ms, h.end_ms, h.quote, h.note,
                    h.review_status, h.review_count, h.last_reviewed_at, h.next_review_at,
                    h.created_at
                FROM transcript_highlights h
                JOIN sources s ON s.id = h.source_id
                WHERE h.id = ?
                """,
                (highlight_id,),
            ).fetchone()
            assert updated is not None
            return self._row_to_dict(updated)

    def delete_highlight(self, highlight_id: str) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute(
                "DELETE FROM transcript_highlights WHERE id = ?",
                (highlight_id,),
            )
            conn.execute(
                "DELETE FROM search_fts WHERE entity_type = 'highlight' AND entity_id = ?",
                (highlight_id,),
            )
            conn.execute(
                "DELETE FROM embeddings WHERE entity_type = 'highlight' AND entity_id = ?",
                (highlight_id,),
            )
            return cur.rowcount > 0


def _dedupe_non_empty(values: list[str] | None) -> list[str]:
    if not values:
        return []
    deduped: list[str] = []
    seen: set[str] = set()
    for val in values:
        if isinstance(val, str):
            cleaned = val.strip()
            if cleaned and cleaned not in seen:
                seen.add(cleaned)
                deduped.append(cleaned)
    return deduped


def resolve_group_scope(
    conn: sqlite3.Connection,
    *,
    scope_source_ids: list[str] | None = None,
    collection_id: str | None = None,
    tag_ids: list[str] | None = None,
) -> tuple[list[str] | None, dict[str, Any]]:
    """Resolve `scope_source_ids`, `collection_id` e `tag_ids` em source_ids ativos.

    Retorna `(resolved_source_ids, metadata)` onde `resolved_source_ids` é `None`
    quando nenhum filtro de escopo foi fornecido, ou uma lista de IDs ativos
    (`sources.deleted_at IS NULL`) quando ao menos um filtro foi informado.
    """
    clean_collection_id = collection_id.strip() if isinstance(collection_id, str) else ""
    cleaned_tag_ids = _dedupe_non_empty(tag_ids)

    has_scope_ids = scope_source_ids is not None
    has_collection = bool(clean_collection_id)
    has_tags = bool(cleaned_tag_ids)

    if not has_scope_ids and not has_collection and not has_tags:
        return None, {}

    metadata: dict[str, Any] = {}
    candidate_lists: list[list[str]] = []

    if has_collection:
        col_row = conn.execute(
            "SELECT id, name FROM collections WHERE id = ?",
            (clean_collection_id,),
        ).fetchone()
        metadata["collection_id"] = clean_collection_id
        if col_row is not None:
            metadata["collection_name"] = str(col_row["name"])
        rows = conn.execute(
            """
            SELECT cs.source_id
            FROM collection_sources cs
            JOIN sources s ON s.id = cs.source_id
            WHERE cs.collection_id = ? AND s.deleted_at IS NULL
            ORDER BY s.created_at ASC, s.id ASC
            """,
            (clean_collection_id,),
        ).fetchall()
        candidate_lists.append([str(row["source_id"]) for row in rows])

    if has_tags:
        tag_map: dict[str, str] = {}
        # Use chunks of 250 because each chunk binds both id and LOWER(name) (2x params).
        for tag_chunk in chunked(cleaned_tag_ids, 250):
            lowered_chunk = [t.lower() for t in tag_chunk]
            placeholders = ",".join("?" for _ in tag_chunk)
            chunk_rows = conn.execute(
                f"""
                SELECT id, name
                FROM tags
                WHERE id IN ({placeholders}) OR LOWER(name) IN ({placeholders})
                """,
                [*tag_chunk, *lowered_chunk],
            ).fetchall()
            for row in chunk_rows:
                tag_map[str(row["id"])] = str(row["name"])
        sorted_tags = sorted(tag_map.items(), key=lambda item: (item[1].lower(), item[0]))
        matched_tag_ids = [tid for tid, _ in sorted_tags]
        matched_tag_names = [tname for _, tname in sorted_tags]
        metadata["tag_ids"] = matched_tag_ids if matched_tag_ids else cleaned_tag_ids
        if matched_tag_names:
            metadata["tag_names"] = matched_tag_names

        if not matched_tag_ids:
            candidate_lists.append([])
        else:
            source_order: dict[str, tuple[str, str]] = {}
            for tid_chunk in chunked(matched_tag_ids):
                tag_placeholders = ",".join("?" for _ in tid_chunk)
                rows = conn.execute(
                    f"""
                    SELECT DISTINCT st.source_id, s.created_at
                    FROM source_tags st
                    JOIN sources s ON s.id = st.source_id
                    WHERE st.tag_id IN ({tag_placeholders}) AND s.deleted_at IS NULL
                    """,
                    tid_chunk,
                ).fetchall()
                for row in rows:
                    sid = str(row["source_id"])
                    source_order[sid] = (str(row["created_at"]), sid)
            candidate_lists.append(
                [sid for sid, _ in sorted(source_order.items(), key=lambda item: item[1])]
            )

    if has_scope_ids:
        deduped_sids = _dedupe_non_empty(scope_source_ids)
        if not deduped_sids:
            candidate_lists.append([])
        else:
            active_set: set[str] = set()
            for sid_chunk in chunked(deduped_sids):
                placeholders = ",".join("?" for _ in sid_chunk)
                rows = conn.execute(
                    f"SELECT id FROM sources WHERE deleted_at IS NULL AND id IN ({placeholders})",
                    sid_chunk,
                ).fetchall()
                active_set.update(str(row["id"]) for row in rows)
            candidate_lists.append([sid for sid in deduped_sids if sid in active_set])

    if not candidate_lists:
        return [], metadata

    # Interseção preservando ordem determinística do primeiro filtro
    resolved = candidate_lists[0]
    for other in candidate_lists[1:]:
        other_set = set(other)
        resolved = [sid for sid in resolved if sid in other_set]

    return resolved, metadata


class CollectionRepository:
    """CRUD de coleções salvas e vínculo N:N com fontes."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def _get_collection_row(
        self, conn: sqlite3.Connection, collection_id: str
    ) -> dict[str, Any] | None:
        row = conn.execute(
            """
            SELECT
                c.id,
                c.name,
                c.description,
                c.created_at,
                c.updated_at,
                COUNT(s.id) AS source_count
            FROM collections c
            LEFT JOIN collection_sources cs ON cs.collection_id = c.id
            LEFT JOIN sources s ON s.id = cs.source_id AND s.deleted_at IS NULL
            WHERE c.id = ?
            GROUP BY c.id
            """,
            (collection_id,),
        ).fetchone()
        return dict(row) if row is not None else None

    def list_collections(self) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT
                    c.id,
                    c.name,
                    c.description,
                    c.created_at,
                    c.updated_at,
                    COUNT(s.id) AS source_count
                FROM collections c
                LEFT JOIN collection_sources cs ON cs.collection_id = c.id
                LEFT JOIN sources s ON s.id = cs.source_id AND s.deleted_at IS NULL
                GROUP BY c.id
                ORDER BY c.name COLLATE NOCASE ASC, c.id ASC
                """
            ).fetchall()
            return [dict(row) for row in rows]

    def create_collection(self, name: str, description: str = "") -> dict[str, Any]:
        clean_name = name.strip()
        if not clean_name:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Nome da coleção não pode ser vazio.",
                status_code=422,
            )
        clean_desc = (description or "").strip()
        cid = new_uuid()
        now = utc_now_iso()
        try:
            with self.db.connect() as conn:
                conn.execute(
                    """
                    INSERT INTO collections (id, name, description, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    (cid, clean_name, clean_desc, now, now),
                )
        except sqlite3.IntegrityError as exc:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Já existe uma coleção com o nome '{clean_name}'.",
                status_code=409,
            ) from exc
        return {
            "id": cid,
            "name": clean_name,
            "description": clean_desc,
            "source_count": 0,
            "created_at": now,
            "updated_at": now,
        }

    def rename_collection(
        self,
        collection_id: str,
        name: str,
        description: str | None = None,
    ) -> dict[str, Any]:
        clean_name = name.strip()
        if not clean_name:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Nome da coleção não pode ser vazio.",
                status_code=422,
            )
        now = utc_now_iso()
        try:
            with self.db.connect() as conn:
                existing = conn.execute(
                    "SELECT id, description FROM collections WHERE id = ?",
                    (collection_id,),
                ).fetchone()
                if existing is None:
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        "Coleção não encontrada.",
                        status_code=404,
                    )
                next_desc = (
                    description.strip() if description is not None else str(existing["description"])
                )
                conn.execute(
                    """
                    UPDATE collections
                    SET name = ?, description = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    (clean_name, next_desc, now, collection_id),
                )
                updated = self._get_collection_row(conn, collection_id)
                assert updated is not None
                return updated
        except sqlite3.IntegrityError as exc:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Já existe uma coleção com o nome '{clean_name}'.",
                status_code=409,
            ) from exc

    def delete_collection(self, collection_id: str) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute("DELETE FROM collections WHERE id = ?", (collection_id,))
            return cur.rowcount > 0

    def attach_sources(self, collection_id: str, source_ids: list[str]) -> dict[str, Any]:
        deduped = _dedupe_non_empty(source_ids)
        now = utc_now_iso()
        with self.db.connect() as conn:
            exists = conn.execute(
                "SELECT 1 FROM collections WHERE id = ?",
                (collection_id,),
            ).fetchone()
            if exists is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Coleção não encontrada.",
                    status_code=404,
                )

            if deduped:
                placeholders = ",".join("?" for _ in deduped)
                active_rows = conn.execute(
                    f"SELECT id FROM sources WHERE deleted_at IS NULL AND id IN ({placeholders})",
                    deduped,
                ).fetchall()
                active_set = {str(r["id"]) for r in active_rows}
                missing = [sid for sid in deduped if sid not in active_set]
                if missing:
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        f"Fonte não encontrada: {missing[0]}.",
                        status_code=404,
                    )

            added = 0
            for sid in deduped:
                cur = conn.execute(
                    """
                    INSERT OR IGNORE INTO collection_sources (collection_id, source_id, added_at)
                    VALUES (?, ?, ?)
                    """,
                    (collection_id, sid, now),
                )
                added += max(0, cur.rowcount)

            row = self._get_collection_row(conn, collection_id)
            source_count = int(row["source_count"]) if row is not None else 0

        return {
            "collection_id": collection_id,
            "added": added,
            "source_ids": deduped,
            "source_count": source_count,
        }

    def detach_sources(self, collection_id: str, source_ids: list[str]) -> dict[str, Any]:
        deduped = _dedupe_non_empty(source_ids)
        with self.db.connect() as conn:
            exists = conn.execute(
                "SELECT 1 FROM collections WHERE id = ?",
                (collection_id,),
            ).fetchone()
            if exists is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Coleção não encontrada.",
                    status_code=404,
                )

            removed = 0
            if deduped:
                placeholders = ",".join("?" for _ in deduped)
                cur = conn.execute(
                    f"""
                    DELETE FROM collection_sources
                    WHERE collection_id = ? AND source_id IN ({placeholders})
                    """,
                    [collection_id, *deduped],
                )
                removed = max(0, cur.rowcount)

            row = self._get_collection_row(conn, collection_id)
            source_count = int(row["source_count"]) if row is not None else 0

        return {
            "collection_id": collection_id,
            "removed": removed,
            "source_ids": deduped,
            "source_count": source_count,
        }


class TagRepository:
    """CRUD de tags leves (nomes únicos case-insensitive) e vínculo N:N com fontes."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def _get_tag_row(self, conn: sqlite3.Connection, tag_id: str) -> dict[str, Any] | None:
        row = conn.execute(
            """
            SELECT
                t.id,
                t.name,
                t.created_at,
                t.updated_at,
                COUNT(s.id) AS source_count
            FROM tags t
            LEFT JOIN source_tags st ON st.tag_id = t.id
            LEFT JOIN sources s ON s.id = st.source_id AND s.deleted_at IS NULL
            WHERE t.id = ?
            GROUP BY t.id
            """,
            (tag_id,),
        ).fetchone()
        return dict(row) if row is not None else None

    def list_tags(self) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT
                    t.id,
                    t.name,
                    t.created_at,
                    t.updated_at,
                    COUNT(s.id) AS source_count
                FROM tags t
                LEFT JOIN source_tags st ON st.tag_id = t.id
                LEFT JOIN sources s ON s.id = st.source_id AND s.deleted_at IS NULL
                GROUP BY t.id
                ORDER BY t.name COLLATE NOCASE ASC, t.id ASC
                """
            ).fetchall()
            return [dict(row) for row in rows]

    def create_tag(self, name: str) -> dict[str, Any]:
        clean_name = name.strip()
        if not clean_name:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Nome da tag não pode ser vazio.",
                status_code=422,
            )
        tid = new_uuid()
        now = utc_now_iso()
        try:
            with self.db.connect() as conn:
                conn.execute(
                    """
                    INSERT INTO tags (id, name, created_at, updated_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    (tid, clean_name, now, now),
                )
        except sqlite3.IntegrityError as exc:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Já existe uma tag com o nome '{clean_name}'.",
                status_code=409,
            ) from exc
        return {
            "id": tid,
            "name": clean_name,
            "source_count": 0,
            "created_at": now,
            "updated_at": now,
        }

    def rename_tag(self, tag_id: str, name: str) -> dict[str, Any]:
        clean_name = name.strip()
        if not clean_name:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Nome da tag não pode ser vazio.",
                status_code=422,
            )
        now = utc_now_iso()
        try:
            with self.db.connect() as conn:
                existing = conn.execute(
                    "SELECT id FROM tags WHERE id = ?",
                    (tag_id,),
                ).fetchone()
                if existing is None:
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        "Tag não encontrada.",
                        status_code=404,
                    )
                conn.execute(
                    "UPDATE tags SET name = ?, updated_at = ? WHERE id = ?",
                    (clean_name, now, tag_id),
                )
                updated = self._get_tag_row(conn, tag_id)
                assert updated is not None
                return updated
        except sqlite3.IntegrityError as exc:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Já existe uma tag com o nome '{clean_name}'.",
                status_code=409,
            ) from exc

    def delete_tag(self, tag_id: str) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute("DELETE FROM tags WHERE id = ?", (tag_id,))
            return cur.rowcount > 0

    def attach_sources(self, tag_id: str, source_ids: list[str]) -> dict[str, Any]:
        deduped = _dedupe_non_empty(source_ids)
        now = utc_now_iso()
        with self.db.connect() as conn:
            exists = conn.execute(
                "SELECT 1 FROM tags WHERE id = ?",
                (tag_id,),
            ).fetchone()
            if exists is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Tag não encontrada.",
                    status_code=404,
                )

            if deduped:
                placeholders = ",".join("?" for _ in deduped)
                active_rows = conn.execute(
                    f"SELECT id FROM sources WHERE deleted_at IS NULL AND id IN ({placeholders})",
                    deduped,
                ).fetchall()
                active_set = {str(r["id"]) for r in active_rows}
                missing = [sid for sid in deduped if sid not in active_set]
                if missing:
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        f"Fonte não encontrada: {missing[0]}.",
                        status_code=404,
                    )

            added = 0
            for sid in deduped:
                cur = conn.execute(
                    """
                    INSERT OR IGNORE INTO source_tags (source_id, tag_id, added_at)
                    VALUES (?, ?, ?)
                    """,
                    (sid, tag_id, now),
                )
                added += max(0, cur.rowcount)

            row = self._get_tag_row(conn, tag_id)
            source_count = int(row["source_count"]) if row is not None else 0

        return {
            "tag_id": tag_id,
            "added": added,
            "source_ids": deduped,
            "source_count": source_count,
        }

    def detach_sources(self, tag_id: str, source_ids: list[str]) -> dict[str, Any]:
        deduped = _dedupe_non_empty(source_ids)
        with self.db.connect() as conn:
            exists = conn.execute(
                "SELECT 1 FROM tags WHERE id = ?",
                (tag_id,),
            ).fetchone()
            if exists is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Tag não encontrada.",
                    status_code=404,
                )

            removed = 0
            if deduped:
                placeholders = ",".join("?" for _ in deduped)
                cur = conn.execute(
                    f"""
                    DELETE FROM source_tags
                    WHERE tag_id = ? AND source_id IN ({placeholders})
                    """,
                    [tag_id, *deduped],
                )
                removed = max(0, cur.rowcount)

            row = self._get_tag_row(conn, tag_id)
            source_count = int(row["source_count"]) if row is not None else 0

        return {
            "tag_id": tag_id,
            "removed": removed,
            "source_ids": deduped,
            "source_count": source_count,
        }
