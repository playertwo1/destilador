"""Rotas de fila de jobs, cancelamento, retry e SSE do Destilador (F1 / PR-03)."""

from __future__ import annotations

import asyncio
import contextlib
import json
import sqlite3
from collections.abc import AsyncIterator
from typing import Annotated, Any

from fastapi import APIRouter, Body, Depends, Header, Query, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid
from packages.domain.version import API_VERSION
from packages.providers.provider_resolver import (
    SUPPORTED_MODEL_PROFILES,
    resolve_model_profile,
)
from packages.storage.db import Database
from packages.storage.jobs import TERMINAL_STATES, JobRepository

MAX_BATCH_DISTILL_ITEMS = 50


class DistillRequestIn(BaseModel):
    """Payload opcional para disparar destilação de uma fonte (§8)."""

    model_config = ConfigDict(extra="forbid")

    kind: str = Field(default="distill", min_length=1, max_length=64)
    params: dict[str, Any] = Field(default_factory=dict)
    lens_ids: list[str] | None = None
    lenses: list[str] | None = None
    model_profile: str = Field(default="local_default", min_length=1, max_length=64)
    reuse_transcript: bool = True
    objective: str | None = Field(default=None, max_length=2000)

    @field_validator("model_profile")
    @classmethod
    def _validate_model_profile(cls, value: str) -> str:
        normalized = value.strip()
        if normalized not in SUPPORTED_MODEL_PROFILES:
            allowed = ", ".join(sorted(SUPPORTED_MODEL_PROFILES))
            raise ValueError(f"model_profile inválido: {value!r}. Valores suportados: {allowed}.")
        return normalized


class BatchDistillRequestIn(BaseModel):
    """Payload para disparar destilação em lote com lentes e perfil compartilhados."""

    model_config = ConfigDict(extra="forbid")

    source_ids: list[str] = Field(min_length=1, max_length=MAX_BATCH_DISTILL_ITEMS)
    kind: str = Field(default="distill", min_length=1, max_length=64)
    params: dict[str, Any] = Field(default_factory=dict)
    lens_ids: list[str] | None = None
    lenses: list[str] | None = None
    model_profile: str = Field(default="local_default", min_length=1, max_length=64)
    reuse_transcript: bool = True
    objective: str | None = Field(default=None, max_length=2000)

    @field_validator("model_profile")
    @classmethod
    def _validate_model_profile(cls, value: str) -> str:
        normalized = value.strip()
        if normalized not in SUPPORTED_MODEL_PROFILES:
            allowed = ", ".join(sorted(SUPPORTED_MODEL_PROFILES))
            raise ValueError(f"model_profile inválido: {value!r}. Valores suportados: {allowed}.")
        return normalized


def _build_distill_job_params(
    db: Database,
    req: DistillRequestIn | BatchDistillRequestIn,
) -> dict[str, Any]:
    job_params = dict(req.params)
    if req.lens_ids is not None:
        job_params["lens_ids"] = list(req.lens_ids)
    if req.lenses is not None:
        job_params["lenses"] = list(req.lenses)
    if "model_profile" in req.model_fields_set:
        requested_profile: str | None = req.model_profile
    elif "model_profile" in job_params:
        raw_param_profile = str(job_params["model_profile"]).strip()
        if raw_param_profile not in SUPPORTED_MODEL_PROFILES:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"model_profile inválido: {job_params['model_profile']!r}.",
                status_code=422,
            )
        requested_profile = raw_param_profile
    else:
        requested_profile = req.model_profile

    resolved = resolve_model_profile(db, requested_profile, require_remote_consent=True)
    job_params["model_profile"] = resolved.canonical

    if "reuse_transcript" in req.model_fields_set:
        job_params["reuse_transcript"] = req.reuse_transcript
    if req.objective is not None:
        job_params["objective"] = req.objective
    return job_params


def _public_job(job: dict[str, Any]) -> dict[str, Any]:
    return {
        "job_id": job["id"],
        "source_id": job["source_id"],
        "source_title": job.get("source_title"),
        "kind": job["kind"],
        "state": job["state"],
        "stage": job["stage"],
        "work_done": job["work_done"],
        "work_total": job["work_total"],
        "error_code": job["error_code"],
        "can_retry": job["can_retry"],
        "attempts": job["attempts"],
        "lease_until": job["lease_until"],
        "heartbeat_at": job["heartbeat_at"],
        "idempotency_key": job["idempotency_key"],
        "parent_job_id": job.get("parent_job_id"),
        "created_at": job["created_at"],
        "updated_at": job["updated_at"],
    }


def _format_sse(event_id: str, event_name: str, payload: dict[str, Any]) -> str:
    data = json.dumps(payload, ensure_ascii=False)
    return f"id: {event_id}\nevent: {event_name}\ndata: {data}\n\n"


def _job_signature(job: dict[str, Any]) -> tuple[Any, ...]:
    return (
        job["state"],
        job["stage"],
        job["work_done"],
        job["updated_at"],
    )


class JobEventHub:
    """Hub compartilhado em processo para multiplexar eventos SSE de jobs via SQLite WAL."""

    def __init__(
        self,
        db: Database,
        repo: JobRepository,
        *,
        poll_interval_s: float = 0.25,
        keepalive_interval_s: float = 15.0,
    ) -> None:
        self.db = db
        self.repo = repo
        self.poll_interval_s = max(0.01, float(poll_interval_s))
        self.keepalive_interval_s = max(0.05, float(keepalive_interval_s))
        self._subscribers: dict[str, set[asyncio.Queue[dict[str, Any] | None]]] = {}
        self._last_signatures: dict[str, tuple[Any, ...]] = {}
        self._dirty_job_ids: set[str] = set()
        self._watcher_task: asyncio.Task[None] | None = None
        self._ro_conn: sqlite3.Connection | None = None
        self._last_data_version: int | None = None
        self.connection_open_count: int = 0

    @property
    def active_watcher_running(self) -> bool:
        return self._watcher_task is not None and not self._watcher_task.done()

    @property
    def watched_job_count(self) -> int:
        return len(self._subscribers)

    def subscriber_count(self, job_id: str) -> int:
        return len(self._subscribers.get(job_id, ()))

    def _open_readonly_conn(self) -> sqlite3.Connection:
        uri = f"{self.db.db_path.resolve().as_uri()}?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=5.0, check_same_thread=False)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout=5000")
        self.connection_open_count += 1
        return conn

    def _close_readonly_conn(self) -> None:
        conn = self._ro_conn
        self._ro_conn = None
        self._last_data_version = None
        if conn is not None:
            with contextlib.suppress(sqlite3.Error):
                conn.close()

    def _poll_once_sync(
        self,
        watched_ids: list[str],
        force_ids: set[str],
    ) -> dict[str, dict[str, Any] | None] | None:
        if not watched_ids:
            return None
        if self._ro_conn is None:
            self._ro_conn = self._open_readonly_conn()

        row = self._ro_conn.execute("PRAGMA data_version").fetchone()
        data_version = int(row[0]) if row is not None else 0
        version_changed = self._last_data_version is None or data_version != self._last_data_version
        if not version_changed and not force_ids:
            return None

        ids_to_query = (
            watched_ids if version_changed else [j for j in watched_ids if j in force_ids]
        )
        self._last_data_version = data_version
        if not ids_to_query:
            return None

        found = self.repo.get_jobs_status_batch(self._ro_conn, ids_to_query)
        return {jid: found.get(jid) for jid in ids_to_query}

    @staticmethod
    def _enqueue_latest(
        queue: asyncio.Queue[dict[str, Any] | None],
        item: dict[str, Any] | None,
    ) -> None:
        if queue.full():
            with contextlib.suppress(asyncio.QueueEmpty):
                queue.get_nowait()
        with contextlib.suppress(asyncio.QueueFull):
            queue.put_nowait(item)

    async def _watch_loop(self) -> None:
        try:
            while self._subscribers:
                watched_ids = list(self._subscribers.keys())
                force_ids = set(self._dirty_job_ids)
                self._dirty_job_ids.clear()

                updates = await asyncio.to_thread(self._poll_once_sync, watched_ids, force_ids)
                if updates:
                    for jid, job_dict in updates.items():
                        subscribers = list(self._subscribers.get(jid, ()))
                        if not subscribers:
                            continue
                        if job_dict is None:
                            self._last_signatures.pop(jid, None)
                            for q in subscribers:
                                self._enqueue_latest(q, None)
                            continue
                        sig = _job_signature(job_dict)
                        prev_sig = self._last_signatures.get(jid)
                        if prev_sig != sig or jid in force_ids:
                            self._last_signatures[jid] = sig
                            for q in subscribers:
                                self._enqueue_latest(q, job_dict)

                if not self._subscribers:
                    break
                await asyncio.sleep(self.poll_interval_s)
        except asyncio.CancelledError:
            raise
        finally:
            await asyncio.to_thread(self._close_readonly_conn)
            self._watcher_task = None

    def subscribe(self, job_id: str) -> asyncio.Queue[dict[str, Any] | None]:
        queue: asyncio.Queue[dict[str, Any] | None] = asyncio.Queue(maxsize=16)
        self._subscribers.setdefault(job_id, set()).add(queue)
        self._dirty_job_ids.add(job_id)
        if self._watcher_task is None or self._watcher_task.done():
            self._watcher_task = asyncio.create_task(self._watch_loop())
        return queue

    def unsubscribe(
        self,
        job_id: str,
        queue: asyncio.Queue[dict[str, Any] | None],
    ) -> None:
        subs = self._subscribers.get(job_id)
        if subs is not None:
            subs.discard(queue)
            if not subs:
                self._subscribers.pop(job_id, None)
                self._last_signatures.pop(job_id, None)
                self._dirty_job_ids.discard(job_id)

        if (
            not self._subscribers
            and self._watcher_task is not None
            and not self._watcher_task.done()
        ):
            self._watcher_task.cancel()

    async def close(self) -> None:
        self._subscribers.clear()
        self._last_signatures.clear()
        self._dirty_job_ids.clear()
        task = self._watcher_task
        if task is not None and not task.done():
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        await asyncio.to_thread(self._close_readonly_conn)


def create_jobs_router(
    db: Database,
    auth_dep: Any,
    *,
    sse_poll_interval_s: float = 0.25,
    sse_keepalive_interval_s: float = 15.0,
    event_hub: JobEventHub | None = None,
) -> APIRouter:
    """Cria router autenticado para submissão, acompanhamento, SSE, cancel e retry de jobs."""
    router = APIRouter(
        prefix=f"/{API_VERSION}",
        tags=["jobs"],
        dependencies=[Depends(auth_dep)],
    )
    repo = JobRepository(db)
    hub = event_hub or JobEventHub(
        db,
        repo,
        poll_interval_s=sse_poll_interval_s,
        keepalive_interval_s=sse_keepalive_interval_s,
    )

    @router.get("/jobs")
    def list_jobs_endpoint(
        active_only: bool = Query(default=False),
        limit: int = Query(default=50, ge=1, le=200),
    ) -> dict[str, Any]:
        jobs = repo.list_jobs(active_only=active_only, limit=limit)
        items = [_public_job(j) for j in jobs]
        return {"items": items, "total": len(items)}

    @router.post("/sources/distill/batch", status_code=202)
    def distill_sources_batch(
        payload: BatchDistillRequestIn,
        idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
    ) -> dict[str, Any]:
        job_params = _build_distill_job_params(db, payload)
        base_key = idempotency_key.strip() if idempotency_key and idempotency_key.strip() else None

        items_out: list[dict[str, Any]] = []
        job_ids: list[str] = []
        queued_count = 0
        error_count = 0

        for idx, raw_source_id in enumerate(payload.source_ids):
            source_id = raw_source_id.strip()
            if not source_id:
                error_count += 1
                items_out.append(
                    {
                        "index": idx,
                        "source_id": raw_source_id,
                        "status": "error",
                        "error": {
                            "code": ErrorCode.VALIDATION_ERROR,
                            "message": "source_id vazio.",
                        },
                    }
                )
                continue

            item_key = f"{base_key}:{idx}:{source_id}" if base_key else new_uuid()
            try:
                job, _created = repo.enqueue_job(
                    source_id=source_id,
                    kind=payload.kind,
                    params=job_params,
                    idempotency_key=item_key,
                )
            except DestiladorError as exc:
                error_count += 1
                items_out.append(
                    {
                        "index": idx,
                        "source_id": source_id,
                        "status": "error",
                        "error": {
                            "code": exc.code,
                            "message": exc.message,
                        },
                    }
                )
                continue

            queued_count += 1
            job_ids.append(str(job["id"]))
            items_out.append(
                {
                    "index": idx,
                    "source_id": source_id,
                    "status": "queued",
                    "job_id": job["id"],
                    "state": job["state"],
                    "stage": job["stage"],
                    "idempotency_key": job["idempotency_key"],
                }
            )

        return {
            "total": len(items_out),
            "queued_count": queued_count,
            "error_count": error_count,
            "job_ids": job_ids,
            "items": items_out,
        }

    @router.post("/sources/{source_id}/distill", status_code=202)
    def distill_source(
        source_id: str,
        payload: Annotated[DistillRequestIn | None, Body()] = None,
        idempotency_key: Annotated[str | None, Header(alias="Idempotency-Key")] = None,
    ) -> dict[str, Any]:
        req = payload or DistillRequestIn()
        job_params = _build_distill_job_params(db, req)
        key = idempotency_key.strip() if idempotency_key and idempotency_key.strip() else new_uuid()
        job, _created = repo.enqueue_job(
            source_id=source_id,
            kind=req.kind,
            params=job_params,
            idempotency_key=key,
        )
        return {
            "job_id": job["id"],
            "state": job["state"],
            "stage": job["stage"],
            "idempotency_key": job["idempotency_key"],
        }

    @router.get("/jobs/{job_id}")
    def get_job(job_id: str) -> dict[str, Any]:
        job = repo.get_job_status(job_id)
        if job is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                f"Job não encontrado: {job_id}.",
                status_code=404,
            )
        return _public_job(job)

    @router.get("/jobs/{job_id}/events")
    async def job_events(
        request: Request,
        job_id: str,
        last_event_id: Annotated[str | None, Header(alias="Last-Event-ID")] = None,
        follow: Annotated[bool, Query()] = False,
    ) -> StreamingResponse:
        initial = await asyncio.to_thread(repo.get_job_status, job_id)
        if initial is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                f"Job não encontrado: {job_id}.",
                status_code=404,
            )

        async def event_stream() -> AsyncIterator[str]:
            seq = 1
            if last_event_id and last_event_id.isdigit():
                seq = int(last_event_id) + 1

            current = initial
            yield _format_sse(str(seq), "job_status", _public_job(current))
            last_signature = _job_signature(current)

            if not follow or current["state"] in TERMINAL_STATES:
                return

            queue = hub.subscribe(job_id)
            try:
                while True:
                    if await request.is_disconnected():
                        return
                    try:
                        next_job = await asyncio.wait_for(
                            queue.get(),
                            timeout=hub.keepalive_interval_s,
                        )
                    except TimeoutError:
                        if await request.is_disconnected():
                            return
                        yield ": keepalive\n\n"
                        continue

                    if next_job is None:
                        return
                    sig = _job_signature(next_job)
                    if sig != last_signature:
                        seq += 1
                        last_signature = sig
                        yield _format_sse(str(seq), "job_status", _public_job(next_job))
                    if next_job["state"] in TERMINAL_STATES:
                        return
            finally:
                hub.unsubscribe(job_id, queue)

        return StreamingResponse(
            event_stream(),
            media_type="text/event-stream",
            headers={
                "Cache-Control": "no-cache",
                "Connection": "keep-alive",
                "X-Accel-Buffering": "no",
            },
        )

    @router.post("/jobs/{job_id}/cancel", status_code=202)
    def cancel_job(job_id: str) -> dict[str, Any]:
        job = repo.request_cancel(job_id)
        return _public_job(job)

    @router.post("/jobs/{job_id}/retry", status_code=202)
    def retry_job(job_id: str) -> dict[str, Any]:
        job = repo.retry_job(job_id)
        return _public_job(job)

    return router
