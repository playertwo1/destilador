"""Repositórios SQLite do Destilador."""

import hashlib
import json
import secrets
from datetime import UTC, datetime, timedelta
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.proof import format_ms_range
from packages.storage.db import _DEFAULT_LENSES, Database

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

    def create_session(self, label: str, ttl_seconds: int = 86400) -> dict[str, Any]:
        session_id = new_uuid()
        token = secrets.token_urlsafe(32)
        token_hash = _hash_secret(token)
        created_at = utc_now_iso()
        expires_at = _future_iso(ttl_seconds)

        with self.db.connect() as conn:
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

        with self.db.connect() as conn:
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

        return self.create_session(label=device_name)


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

    def list_lenses(self) -> list[dict[str, Any]]:
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT id, key, title, description, prompt, output_schema_version, version, enabled
                FROM lenses
                ORDER BY key ASC, version DESC
                """
            ).fetchall()
            return [{**dict(row), "enabled": bool(row["enabled"])} for row in rows]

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
        with self.db.connect() as conn:
            row = conn.execute(
                "SELECT COALESCE(MAX(version), 0) AS max_ver FROM lenses WHERE key = ?",
                (key,),
            ).fetchone()
            next_version = int(row["max_ver"]) + 1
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
        }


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
            SELECT j.source_id, j.state, j.work_done, j.work_total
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

        enriched: list[dict[str, Any]] = []
        for row in rows:
            item = dict(row)
            sid = item["id"]
            job = latest_jobs.get(sid)
            if job is None:
                item["status"] = "ready"
                item["progress"] = None
            else:
                raw_state = job["state"]
                item["status"] = "ready" if raw_state == "succeeded" else raw_state
                work_total = job["work_total"]
                if (
                    raw_state in _ACTIVE_JOB_STATES
                    and work_total is not None
                    and work_total > 0
                ):
                    item["progress"] = round(job["work_done"] / work_total, 4)
                else:
                    item["progress"] = None
            item["insights_count"] = insights_map.get(sid, 0)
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

    def get_source(
        self, source_id: str, include_deleted: bool = False
    ) -> dict[str, Any] | None:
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
                clauses.append(
                    f"COALESCE({latest_job_state_sql}, 'succeeded') = 'succeeded'"
                )
            else:
                clauses.append(f"{latest_job_state_sql} = ?")
                params.append(status)
        if lens:
            clauses.append(
                "EXISTS (SELECT 1 FROM runs r JOIN lenses l ON l.id = r.lens_id "
                "WHERE r.source_id = s.id AND (l.key = ? OR l.id = ?))"
            )
            params.extend([lens, lens])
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
        return {
            "id": str(row["id"]),
            "source_id": str(row["source_id"]),
            "transcript_id": str(row["transcript_id"]),
            "segment_id": str(row["segment_id"]),
            "start_ms": start_ms,
            "end_ms": end_ms,
            "formatted_range": format_ms_range(start_ms, end_ms),
            "quote": str(row["quote"]),
            "note": str(row["note"]) if row["note"] is not None else None,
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
                quote.strip()
                if isinstance(quote, str) and quote.strip()
                else canonical_text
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
                    id, source_id, transcript_id, segment_id,
                    start_ms, end_ms, quote, note, created_at
                FROM transcript_highlights
                WHERE source_id = ?
                ORDER BY start_ms ASC, created_at ASC
                """,
                (source_id,),
            ).fetchall()
            return [self._row_to_dict(row) for row in rows]

    def get_highlight(self, highlight_id: str) -> dict[str, Any] | None:
        with self.db.connect() as conn:
            row = conn.execute(
                """
                SELECT
                    id, source_id, transcript_id, segment_id,
                    start_ms, end_ms, quote, note, created_at
                FROM transcript_highlights
                WHERE id = ?
                """,
                (highlight_id,),
            ).fetchone()
            return self._row_to_dict(row) if row is not None else None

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
            return cur.rowcount > 0
