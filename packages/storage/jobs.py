"""Repositório persistente de jobs com fila, lease, heartbeat, checkpoint e idempotência."""

from __future__ import annotations

import hashlib
import json
import sqlite3
from datetime import UTC, datetime, timedelta
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database

PIPELINE_STAGES: tuple[str, ...] = (
    "ingesting",
    "transcribing",
    "segmenting",
    "extracting",
    "indexing",
)

ACTIVE_STATES: frozenset[str] = frozenset(PIPELINE_STAGES)
TERMINAL_STATES: frozenset[str] = frozenset({"succeeded", "partial", "failed", "canceled"})
RETRYABLE_STATES: frozenset[str] = frozenset({"failed", "canceled", "partial"})
JOB_STATES: frozenset[str] = frozenset({"queued", *PIPELINE_STAGES, *TERMINAL_STATES})

_META_KEY = "_meta"


def _iso(dt: datetime) -> str:
    return dt.astimezone(UTC).isoformat().replace("+00:00", "Z")


def compute_params_hash(params: dict[str, Any] | None) -> str:
    """Calcula SHA-256 canônico dos parâmetros de entrada do job."""
    clean = {k: v for k, v in (params or {}).items() if k != _META_KEY}
    canonical = json.dumps(clean, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def _split_params_and_meta(raw_json: str | None) -> tuple[dict[str, Any], dict[str, Any]]:
    if not raw_json:
        return {}, {}
    try:
        parsed = json.loads(raw_json)
    except json.JSONDecodeError:
        return {}, {}
    if not isinstance(parsed, dict):
        return {}, {}
    meta = parsed.get(_META_KEY)
    meta_dict = dict(meta) if isinstance(meta, dict) else {}
    user_params = {k: v for k, v in parsed.items() if k != _META_KEY}
    return user_params, meta_dict


def _merge_params_and_meta(user_params: dict[str, Any], meta: dict[str, Any]) -> str:
    payload = {k: v for k, v in user_params.items() if k != _META_KEY}
    payload[_META_KEY] = meta
    return json.dumps(payload, sort_keys=True, ensure_ascii=False)


DEFAULT_MAX_ATTEMPTS = 3


def _row_to_job(row: sqlite3.Row, max_attempts: int = DEFAULT_MAX_ATTEMPTS) -> dict[str, Any]:
    data = dict(row)
    user_params, meta = _split_params_and_meta(data.get("params_json"))
    params_hash = meta.get("params_hash") or compute_params_hash(user_params)
    raw_checkpoint = meta.get("checkpoint")
    checkpoint = dict(raw_checkpoint) if isinstance(raw_checkpoint, dict) else {}
    raw_completed = meta.get("completed_stages")
    completed_stages = list(raw_completed) if isinstance(raw_completed, list) else []
    lease_owner = meta.get("lease_owner") or meta.get("worker_id")
    attempts = int(data.get("attempts") or 0)
    data["params"] = user_params
    data["params_hash"] = params_hash
    data["checkpoint"] = checkpoint
    data["completed_stages"] = completed_stages
    data["worker_id"] = meta.get("worker_id")
    data["lease_owner"] = lease_owner
    data["parent_job_id"] = meta.get("parent_job_id")
    data["can_retry"] = (
        data["state"] in RETRYABLE_STATES
        and attempts < max_attempts
        and data.get("error_code") != "MAX_ATTEMPTS_EXCEEDED"
    )
    return data


class JobRepository:
    """Gerencia ciclo de vida completo de jobs no SQLite."""

    def __init__(self, db: Database) -> None:
        self.db = db

    def enqueue_job(
        self,
        source_id: str,
        kind: str,
        params: dict[str, Any] | None,
        idempotency_key: str,
        parent_job_id: str | None = None,
    ) -> tuple[dict[str, Any], bool]:
        """Enfileira um novo job ou retorna o existente se idempotente.

        Retorna ``(job, created)``. Se ``idempotency_key`` já existir com
        ``source_id``, ``kind`` ou ``params_hash`` divergentes, lança ``CONFLICT`` (409).
        """
        if not idempotency_key or not idempotency_key.strip():
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "idempotency_key é obrigatório.",
                status_code=400,
            )

        clean_params = {k: v for k, v in (params or {}).items() if k != _META_KEY}
        params_hash = compute_params_hash(clean_params)
        now = utc_now_iso()
        job_id = new_uuid()
        meta: dict[str, Any] = {
            "params_hash": params_hash,
            "completed_stages": [],
            "checkpoint": {},
            "worker_id": None,
            "lease_owner": None,
            "parent_job_id": parent_job_id,
        }
        params_json = _merge_params_and_meta(clean_params, meta)

        with self.db.connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            existing = conn.execute(
                "SELECT * FROM jobs WHERE idempotency_key = ? LIMIT 1",
                (idempotency_key,),
            ).fetchone()
            if existing is not None:
                existing_job = _row_to_job(existing)
                if (
                    existing_job["source_id"] == source_id
                    and existing_job["kind"] == kind
                    and existing_job["params_hash"] == params_hash
                ):
                    return existing_job, False
                raise DestiladorError(
                    ErrorCode.CONFLICT,
                    "Idempotency-Key já utilizada com parâmetros diferentes.",
                    status_code=409,
                )

            source_row = conn.execute(
                "SELECT id FROM sources WHERE id = ? AND deleted_at IS NULL",
                (source_id,),
            ).fetchone()
            if source_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Fonte não encontrada: {source_id}.",
                    status_code=404,
                )

            conn.execute(
                """
                INSERT INTO jobs (
                    id, source_id, kind, params_json, state, stage,
                    work_done, work_total, attempts, lease_until,
                    heartbeat_at, error_code, idempotency_key,
                    created_at, updated_at
                )
                VALUES (?, ?, ?, ?, 'queued', 'queued', 0, NULL, 0, NULL, NULL, NULL, ?, ?, ?)
                """,
                (job_id, source_id, kind, params_json, idempotency_key, now, now),
            )
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            assert row is not None
            return _row_to_job(row), True

    def get_job(self, job_id: str) -> dict[str, Any] | None:
        """Retorna um job por ID ou ``None`` se não existir."""
        with self.db.connect() as conn:
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            return _row_to_job(row) if row is not None else None

    def get_job_status(
        self,
        job_id: str,
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
    ) -> dict[str, Any] | None:
        """Retorna campos escalares de status do job sem decodificar `params_json`."""
        with self.db.connect() as conn:
            row = conn.execute(
                """
                SELECT
                    j.id,
                    j.source_id,
                    s.title AS source_title,
                    j.kind,
                    j.state,
                    j.stage,
                    j.work_done,
                    j.work_total,
                    j.attempts,
                    j.lease_until,
                    j.heartbeat_at,
                    j.error_code,
                    j.idempotency_key,
                    j.created_at,
                    j.updated_at,
                    json_extract(j.params_json, '$._meta.parent_job_id') AS parent_job_id,
                    json_extract(j.params_json, '$._meta.lease_owner') AS lease_owner,
                    json_extract(j.params_json, '$._meta.worker_id') AS worker_id
                FROM jobs j
                LEFT JOIN sources s ON s.id = j.source_id
                WHERE j.id = ?
                """,
                (job_id,),
            ).fetchone()
            if row is None:
                return None
            return self._status_row_to_dict(row, max_attempts=max_attempts)

    def get_jobs_status_batch(
        self,
        conn: sqlite3.Connection,
        job_ids: list[str] | tuple[str, ...] | set[str],
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
    ) -> dict[str, dict[str, Any]]:
        """Consulta status de múltiplos jobs reutilizando uma conexão SQLite existente."""
        unique_ids = list(dict.fromkeys(str(jid) for jid in job_ids if jid))
        if not unique_ids:
            return {}
        results: dict[str, dict[str, Any]] = {}
        from packages.storage.db import chunked

        for id_chunk in chunked(unique_ids):
            placeholders = ",".join("?" for _ in id_chunk)
            rows = conn.execute(
                f"""
                SELECT
                    j.id,
                    j.source_id,
                    s.title AS source_title,
                    j.kind,
                    j.state,
                    j.stage,
                    j.work_done,
                    j.work_total,
                    j.attempts,
                    j.lease_until,
                    j.heartbeat_at,
                    j.error_code,
                    j.idempotency_key,
                    j.created_at,
                    j.updated_at,
                    json_extract(j.params_json, '$._meta.parent_job_id') AS parent_job_id,
                    json_extract(j.params_json, '$._meta.lease_owner') AS lease_owner,
                    json_extract(j.params_json, '$._meta.worker_id') AS worker_id
                FROM jobs j
                LEFT JOIN sources s ON s.id = j.source_id
                WHERE j.id IN ({placeholders})
                """,
                id_chunk,
            ).fetchall()
            for row in rows:
                results[str(row["id"])] = self._status_row_to_dict(
                    row,
                    max_attempts=max_attempts,
                )
        return results

    @staticmethod
    def _status_row_to_dict(
        row: Any,
        *,
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
    ) -> dict[str, Any]:
        data = dict(row)
        attempts = int(data.get("attempts") or 0)
        data["lease_owner"] = data.get("lease_owner") or data.get("worker_id")
        data["can_retry"] = (
            data["state"] in RETRYABLE_STATES
            and attempts < max_attempts
            and data.get("error_code") != "MAX_ATTEMPTS_EXCEEDED"
        )
        return data

    def list_jobs(
        self,
        *,
        active_only: bool = False,
        limit: int = 50,
        max_attempts: int = DEFAULT_MAX_ATTEMPTS,
    ) -> list[dict[str, Any]]:
        """Lista jobs ativos ou recentes ordenados por criação, incluindo `source_title`."""
        capped_limit = max(1, min(int(limit), 200))
        with self.db.connect() as conn:
            if active_only:
                active_states = ("queued", *PIPELINE_STAGES)
                placeholders = ",".join("?" for _ in active_states)
                rows = conn.execute(
                    f"""
                    SELECT
                        j.id,
                        j.source_id,
                        s.title AS source_title,
                        j.kind,
                        j.state,
                        j.stage,
                        j.work_done,
                        j.work_total,
                        j.attempts,
                        j.lease_until,
                        j.heartbeat_at,
                        j.error_code,
                        j.idempotency_key,
                        j.created_at,
                        j.updated_at,
                        json_extract(j.params_json, '$._meta.parent_job_id') AS parent_job_id,
                        json_extract(j.params_json, '$._meta.lease_owner') AS lease_owner,
                        json_extract(j.params_json, '$._meta.worker_id') AS worker_id
                    FROM jobs j
                    LEFT JOIN sources s ON s.id = j.source_id
                    WHERE j.state IN ({placeholders})
                    ORDER BY j.created_at ASC, j.rowid ASC
                    LIMIT ?
                    """,
                    [*active_states, capped_limit],
                ).fetchall()
            else:
                rows = conn.execute(
                    """
                    SELECT
                        j.id,
                        j.source_id,
                        s.title AS source_title,
                        j.kind,
                        j.state,
                        j.stage,
                        j.work_done,
                        j.work_total,
                        j.attempts,
                        j.lease_until,
                        j.heartbeat_at,
                        j.error_code,
                        j.idempotency_key,
                        j.created_at,
                        j.updated_at,
                        json_extract(j.params_json, '$._meta.parent_job_id') AS parent_job_id,
                        json_extract(j.params_json, '$._meta.lease_owner') AS lease_owner,
                        json_extract(j.params_json, '$._meta.worker_id') AS worker_id
                    FROM jobs j
                    LEFT JOIN sources s ON s.id = j.source_id
                    ORDER BY j.created_at DESC, j.rowid DESC
                    LIMIT ?
                    """,
                    (capped_limit,),
                ).fetchall()
            return [self._status_row_to_dict(row, max_attempts=max_attempts) for row in rows]

    def save_asr_window(
        self,
        job_id: str,
        window_index: int,
        offset_ms: int,
        segments: list[dict[str, Any]],
    ) -> None:
        """Persiste ou atualiza uma janela ASR individual na tabela `job_asr_windows`."""
        now = utc_now_iso()
        segments_json = json.dumps(segments, ensure_ascii=False)
        with self.db.connect() as conn:
            conn.execute(
                """
                INSERT INTO job_asr_windows (
                    job_id, window_index, offset_ms, segments_json, created_at
                )
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(job_id, window_index) DO UPDATE SET
                    offset_ms = excluded.offset_ms,
                    segments_json = excluded.segments_json,
                    created_at = excluded.created_at
                """,
                (job_id, int(window_index), int(offset_ms), segments_json, now),
            )

    def load_asr_windows(self, job_id: str) -> list[tuple[int, int, list[dict[str, Any]]]]:
        """Carrega janelas ASR já concluídas ordenadas por `window_index`."""
        with self.db.connect() as conn:
            rows = conn.execute(
                """
                SELECT window_index, offset_ms, segments_json
                FROM job_asr_windows
                WHERE job_id = ?
                ORDER BY window_index ASC
                """,
                (job_id,),
            ).fetchall()
        loaded: list[tuple[int, int, list[dict[str, Any]]]] = []
        for row in rows:
            try:
                parsed = json.loads(str(row["segments_json"]))
            except json.JSONDecodeError:
                parsed = []
            segs = parsed if isinstance(parsed, list) else []
            loaded.append((int(row["window_index"]), int(row["offset_ms"]), segs))
        return loaded

    def delete_asr_windows(self, job_id: str) -> int:
        """Remove janelas temporárias de checkpoint ASR de um job."""
        with self.db.connect() as conn:
            cur = conn.execute("DELETE FROM job_asr_windows WHERE job_id = ?", (job_id,))
            return max(0, cur.rowcount)

    def acquire_next_job(
        self,
        worker_id: str,
        lease_seconds: int = 30,
        max_attempts: int = 3,
    ) -> dict[str, Any] | None:
        """Adquire atomicamente o próximo job elegível ou com lease expirado.

        Jobs elegíveis que já atingiram ``max_attempts`` são encerrados como ``failed``
        com ``error_code='MAX_ATTEMPTS_EXCEEDED'`` e nunca mais são readquiridos.
        """
        now_dt = datetime.now(UTC)
        now = _iso(now_dt)
        lease_until = _iso(now_dt + timedelta(seconds=lease_seconds))
        active_placeholders = ", ".join("?" for _ in PIPELINE_STAGES)
        effective_max_attempts = max(1, int(max_attempts))

        with self.db.connect() as conn:
            # Pré-checagem somente leitura evita lock de escrita (BEGIN IMMEDIATE) em fila ociosa.
            has_candidate = conn.execute(
                f"""
                SELECT 1 FROM jobs
                WHERE state = 'queued'
                   OR (
                        state IN ({active_placeholders})
                        AND (lease_until IS NULL OR lease_until < ?)
                    )
                LIMIT 1
                """,
                (*PIPELINE_STAGES, now),
            ).fetchone()
            if has_candidate is None:
                return None

            conn.execute("BEGIN IMMEDIATE")
            conn.execute(
                f"""
                UPDATE jobs
                SET state = 'failed',
                    lease_until = NULL,
                    error_code = 'MAX_ATTEMPTS_EXCEEDED',
                    updated_at = ?
                WHERE (
                    state = 'queued'
                    OR (
                        state IN ({active_placeholders})
                        AND (lease_until IS NULL OR lease_until < ?)
                    )
                )
                AND attempts >= ?
                """,
                (now, *PIPELINE_STAGES, now, effective_max_attempts),
            )
            row = conn.execute(
                f"""
                SELECT * FROM jobs
                WHERE (
                    state = 'queued'
                    OR (
                        state IN ({active_placeholders})
                        AND (lease_until IS NULL OR lease_until < ?)
                    )
                )
                AND attempts < ?
                ORDER BY created_at ASC
                LIMIT 1
                """,
                (*PIPELINE_STAGES, now, effective_max_attempts),
            ).fetchone()
            if row is None:
                return None

            user_params, meta = _split_params_and_meta(row["params_json"])
            meta["worker_id"] = worker_id
            meta["lease_owner"] = worker_id
            meta.setdefault("params_hash", compute_params_hash(user_params))
            meta.setdefault("completed_stages", [])
            meta.setdefault("checkpoint", {})
            updated_params_json = _merge_params_and_meta(user_params, meta)

            conn.execute(
                """
                UPDATE jobs
                SET attempts = attempts + 1,
                    lease_until = ?,
                    heartbeat_at = ?,
                    params_json = ?,
                    updated_at = ?
                WHERE id = ?
                """,
                (lease_until, now, updated_params_json, now, row["id"]),
            )
            updated = conn.execute("SELECT * FROM jobs WHERE id = ?", (row["id"],)).fetchone()
            assert updated is not None
            return _row_to_job(updated)

    def heartbeat(
        self,
        job_id: str,
        lease_seconds: int = 30,
        worker_id: str | None = None,
    ) -> bool:
        """Renova o lease do job; recusa se terminal ou se ``worker_id`` != ``lease_owner``."""
        now_dt = datetime.now(UTC)
        now = _iso(now_dt)
        lease_until = _iso(now_dt + timedelta(seconds=lease_seconds))

        with self.db.connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute(
                """
                SELECT
                    state,
                    json_extract(params_json, '$._meta.lease_owner') AS lease_owner,
                    json_extract(params_json, '$._meta.worker_id') AS worker_id
                FROM jobs
                WHERE id = ?
                """,
                (job_id,),
            ).fetchone()
            if row is None or row["state"] in TERMINAL_STATES:
                return False
            if worker_id is not None:
                lease_owner = row["lease_owner"] or row["worker_id"]
                if lease_owner != worker_id:
                    return False
            cur = conn.execute(
                """
                UPDATE jobs
                SET lease_until = ?,
                    heartbeat_at = ?,
                    updated_at = ?
                WHERE id = ?
                """,
                (lease_until, now, now, job_id),
            )
            return cur.rowcount == 1

    def save_checkpoint(
        self,
        job_id: str,
        stage: str,
        work_done: int,
        work_total: int | None = None,
        checkpoint_data: dict[str, Any] | None = None,
        worker_id: str | None = None,
    ) -> dict[str, Any]:
        """Persiste checkpoint sem regredir job terminal nem permitir escrita sem lease."""
        if stage not in JOB_STATES:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"Estado de job inválido: {stage}.",
                status_code=400,
            )

        now = utc_now_iso()
        with self.db.connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Job não encontrado: {job_id}.",
                    status_code=404,
                )
            if row["state"] in TERMINAL_STATES:
                return _row_to_job(row)

            user_params, meta = _split_params_and_meta(row["params_json"])
            if worker_id is not None:
                lease_owner = meta.get("lease_owner") or meta.get("worker_id")
                if lease_owner != worker_id:
                    return _row_to_job(row)

            raw_checkpoint = meta.get("checkpoint")
            existing_checkpoint = dict(raw_checkpoint) if isinstance(raw_checkpoint, dict) else {}
            if checkpoint_data:
                if "completed_stages" in checkpoint_data and isinstance(
                    checkpoint_data["completed_stages"], list
                ):
                    meta["completed_stages"] = list(checkpoint_data["completed_stages"])
                for key, value in checkpoint_data.items():
                    if key == "asr_window_results" and value is None:
                        existing_checkpoint.pop("asr_window_results", None)
                    else:
                        existing_checkpoint[key] = value
            meta["checkpoint"] = existing_checkpoint
            meta.setdefault("params_hash", compute_params_hash(user_params))
            meta.setdefault("completed_stages", [])
            updated_params_json = _merge_params_and_meta(user_params, meta)

            conn.execute(
                """
                UPDATE jobs
                SET state = ?,
                    stage = ?,
                    work_done = ?,
                    work_total = ?,
                    params_json = ?,
                    updated_at = ?
                WHERE id = ?
                """,
                (
                    stage,
                    stage,
                    max(0, int(work_done)),
                    work_total,
                    updated_params_json,
                    now,
                    job_id,
                ),
            )
            updated = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            assert updated is not None
            return _row_to_job(updated)

    def request_cancel(self, job_id: str) -> dict[str, Any]:
        """Marca o job como cancelado, libera lease e preserva dados já persistidos."""
        now = utc_now_iso()
        with self.db.connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Job não encontrado: {job_id}.",
                    status_code=404,
                )
            if row["state"] in ("succeeded", "partial", "failed", "canceled"):
                return _row_to_job(row)

            conn.execute(
                """
                UPDATE jobs
                SET state = 'canceled',
                    lease_until = NULL,
                    updated_at = ?
                WHERE id = ?
                """,
                (now, job_id),
            )
            conn.execute("DELETE FROM job_asr_windows WHERE job_id = ?", (job_id,))
            updated = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            assert updated is not None
            return _row_to_job(updated)

    def complete_job(
        self,
        job_id: str,
        final_state: str = "succeeded",
        error_code: str | None = None,
        worker_id: str | None = None,
    ) -> dict[str, Any]:
        """Finaliza job como ``succeeded``, ``partial`` ou ``failed``."""
        if final_state not in ("succeeded", "partial", "failed"):
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"Estado final inválido: {final_state}.",
                status_code=400,
            )

        now = utc_now_iso()
        with self.db.connect() as conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Job não encontrado: {job_id}.",
                    status_code=404,
                )
            if row["state"] in TERMINAL_STATES:
                return _row_to_job(row)
            if worker_id is not None:
                _, meta = _split_params_and_meta(row["params_json"])
                lease_owner = meta.get("lease_owner") or meta.get("worker_id")
                if lease_owner != worker_id:
                    return _row_to_job(row)

            next_stage = row["stage"] if final_state == "failed" else final_state
            updated_params_json = row["params_json"]
            has_legacy_asr = conn.execute(
                """
                SELECT 1 FROM jobs
                WHERE id = ?
                  AND json_extract(params_json, '$._meta.checkpoint.asr_window_results') IS NOT NULL
                """,
                (job_id,),
            ).fetchone()
            if has_legacy_asr is not None:
                user_params, meta = _split_params_and_meta(row["params_json"])
                raw_ckpt = meta.get("checkpoint")
                if isinstance(raw_ckpt, dict) and "asr_window_results" in raw_ckpt:
                    cleaned_ckpt = dict(raw_ckpt)
                    cleaned_ckpt.pop("asr_window_results", None)
                    meta["checkpoint"] = cleaned_ckpt
                    updated_params_json = _merge_params_and_meta(user_params, meta)

            conn.execute(
                """
                UPDATE jobs
                SET state = ?,
                    stage = ?,
                    lease_until = NULL,
                    error_code = ?,
                    params_json = ?,
                    updated_at = ?
                WHERE id = ?
                """,
                (final_state, next_stage, error_code, updated_params_json, now, job_id),
            )
            conn.execute("DELETE FROM job_asr_windows WHERE job_id = ?", (job_id,))
            updated = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            assert updated is not None
            return _row_to_job(updated)

    def retry_job(self, job_id: str, max_attempts: int = DEFAULT_MAX_ATTEMPTS) -> dict[str, Any]:
        """Cria um novo job ligado ao anterior se estiver em estado retentável."""
        existing = self.get_job(job_id)
        if existing is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                f"Job não encontrado: {job_id}.",
                status_code=404,
            )
        if existing["state"] not in RETRYABLE_STATES:
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Job no estado '{existing['state']}' não pode ser retentado.",
                status_code=409,
            )
        if (
            existing["attempts"] >= max_attempts
            or existing.get("error_code") == "MAX_ATTEMPTS_EXCEEDED"
        ):
            raise DestiladorError(
                ErrorCode.CONFLICT,
                f"Job atingiu o limite máximo de tentativas ({max_attempts}).",
                status_code=409,
            )

        new_key = f"retry:{job_id}:{new_uuid()}"
        retried, _ = self.enqueue_job(
            source_id=existing["source_id"],
            kind=existing["kind"],
            params=existing["params"],
            idempotency_key=new_key,
            parent_job_id=job_id,
        )
        return retried
