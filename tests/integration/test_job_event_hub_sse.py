"""Testes de integração do hub compartilhado de eventos SSE (JobEventHub) e /v1/jobs/{id}/events."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.responses import JSONResponse

from packages.domain.errors import DestiladorError
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database
from packages.storage.jobs import JobRepository
from services.api.job_events import JobEventHub
from services.api.routes_jobs import create_jobs_router


def _make_db(tmp_path: Path) -> Database:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    return db


def _seed_source(db: Database) -> str:
    source_id = new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, canonical_url, external_id, title,
                duration_ms, language, permission_basis, created_at, deleted_at
            )
            VALUES (
                ?, 'local_file', NULL, NULL, 'Fonte SSE Hub',
                60000, 'pt-BR', 'user_upload', ?, NULL
            )
            """,
            (source_id, now),
        )
    return source_id


def _make_app(db: Database, hub: JobEventHub) -> FastAPI:
    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def _handle_error(_request: Any, exc: DestiladorError) -> Any:
        return JSONResponse(status_code=exc.status_code, content=exc.to_envelope())

    app.include_router(
        create_jobs_router(db=db, auth_dep=lambda: {"id": "sess-test"}, event_hub=hub)
    )
    return app


class _AsgiSseStream:
    """Cliente ASGI streaming real para testar SSE, keepalive e http.disconnect sem buffering."""

    def __init__(
        self,
        app: FastAPI,
        path: str,
        *,
        query_string: str = "",
        headers: dict[str, str] | None = None,
    ) -> None:
        self._receive_queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue()
        self.chunks: asyncio.Queue[str | None] = asyncio.Queue()
        self.status_code: int | None = None
        self.headers: dict[str, str] = {}
        self._started = asyncio.Event()

        raw_headers = [
            (k.lower().encode("latin-1"), v.encode("latin-1")) for k, v in (headers or {}).items()
        ]
        scope: dict[str, Any] = {
            "type": "http",
            "asgi": {"version": "3.0"},
            "http_version": "1.1",
            "method": "GET",
            "scheme": "http",
            "path": path,
            "raw_path": path.encode("ascii"),
            "query_string": query_string.encode("ascii"),
            "headers": raw_headers,
            "client": ("127.0.0.1", 12345),
            "server": ("127.0.0.1", 8765),
        }

        async def _receive() -> dict[str, Any]:
            return await self._receive_queue.get()

        async def _send(message: dict[str, Any]) -> None:
            msg_type = message["type"]
            if msg_type == "http.response.start":
                self.status_code = int(message["status"])
                self.headers = {
                    k.decode("latin-1").lower(): v.decode("latin-1")
                    for k, v in message.get("headers", [])
                }
                self._started.set()
            elif msg_type == "http.response.body":
                body = message.get("body", b"")
                if body:
                    await self.chunks.put(body.decode("utf-8"))
                if not message.get("more_body", False):
                    await self.chunks.put(None)

        self._task = asyncio.create_task(app(scope, _receive, _send))

    async def wait_started(self, timeout: float = 2.0) -> None:
        await asyncio.wait_for(self._started.wait(), timeout=timeout)

    async def next_chunk(self, timeout: float = 2.0) -> str | None:
        return await asyncio.wait_for(self.chunks.get(), timeout=timeout)

    async def read_all(self, timeout: float = 5.0) -> str:
        parts: list[str] = []
        while True:
            chunk = await self.next_chunk(timeout=timeout)
            if chunk is None:
                break
            parts.append(chunk)
        await asyncio.wait_for(self._task, timeout=timeout)
        return "".join(parts)

    async def disconnect(self, timeout: float = 2.0) -> None:
        await self._receive_queue.put({"type": "http.disconnect"})
        await asyncio.wait_for(self._task, timeout=timeout)


def _parse_sse_events(raw_text: str) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    cur_id: str | None = None
    cur_event: str | None = None
    data_lines: list[str] = []
    for line in raw_text.splitlines():
        if line == "":
            if data_lines:
                events.append(
                    {
                        "id": cur_id,
                        "event": cur_event,
                        "data": json.loads("\n".join(data_lines)),
                    }
                )
            cur_id = None
            cur_event = None
            data_lines = []
            continue
        if line.startswith(":"):
            continue
        if line.startswith("id: "):
            cur_id = line.removeprefix("id: ")
        elif line.startswith("event: "):
            cur_event = line.removeprefix("event: ")
        elif line.startswith("data: "):
            data_lines.append(line.removeprefix("data: "))
    return events


def test_sse_follow_stays_open_past_60_ticks_emits_keepalive_and_delivers_until_terminal(
    tmp_path: Path,
) -> None:
    """SSE follow=true não fecha em 60 iterações/15s, emite : keepalive e entrega até terminal."""

    async def _run() -> None:
        db = _make_db(tmp_path)
        source_id = _seed_source(db)
        repo = JobRepository(db)
        job, _ = repo.enqueue_job(source_id, "distill", {}, "idem-sse-long")
        job_id = str(job["id"])

        hub = JobEventHub(
            db,
            poll_interval=0.01,
            keepalive_interval=0.04,
            disconnect_check_interval=0.02,
        )
        app = _make_app(db, hub)

        stream = _AsgiSseStream(
            app,
            f"/v1/jobs/{job_id}/events",
            query_string="follow=true",
            headers={"Last-Event-ID": "10"},
        )
        await stream.wait_started()
        assert stream.status_code == 200
        assert "text/event-stream" in stream.headers["content-type"]

        async def _drive_job() -> None:
            # Aguarda >70 ticks do watcher (acima do antigo limite de 60) e múltiplos keepalives.
            await asyncio.sleep(0.75)
            repo.save_checkpoint(job_id, stage="transcribing", work_done=1, work_total=3)
            await asyncio.sleep(0.08)
            repo.save_checkpoint(job_id, stage="extracting", work_done=2, work_total=3)
            await asyncio.sleep(0.08)
            repo.complete_job(job_id, final_state="succeeded")

        driver = asyncio.create_task(_drive_job())
        raw_text = await stream.read_all()
        await driver

        await asyncio.sleep(0.05)
        assert not hub.is_watching
        assert hub.subscriber_count == 0

        keepalives = [line for line in raw_text.splitlines() if line == ": keepalive"]
        assert len(keepalives) >= 3

        events = _parse_sse_events(raw_text)
        assert [ev["id"] for ev in events] == ["11", "12", "13", "14"]
        assert all(ev["event"] == "job_status" for ev in events)
        assert [ev["data"]["state"] for ev in events] == [
            "queued",
            "transcribing",
            "extracting",
            "succeeded",
        ]
        assert events[-1]["data"]["job_id"] == job_id

    asyncio.run(_run())


def test_sse_client_disconnect_cancels_subscriber_and_releases_hub_watcher(
    tmp_path: Path,
) -> None:
    """Desconexão do cliente SSE remove assinante e encerra observador quando último cliente sai."""

    async def _run() -> None:
        db = _make_db(tmp_path)
        source_id = _seed_source(db)
        repo = JobRepository(db)
        job, _ = repo.enqueue_job(source_id, "distill", {}, "idem-sse-disconnect")
        job_id = str(job["id"])

        hub = JobEventHub(
            db,
            poll_interval=0.01,
            keepalive_interval=0.05,
            disconnect_check_interval=0.02,
        )
        app = _make_app(db, hub)

        stream = _AsgiSseStream(
            app,
            f"/v1/jobs/{job_id}/events",
            query_string="follow=true",
        )
        await stream.wait_started()
        assert stream.status_code == 200

        # Recebe evento inicial e um keepalive.
        first_chunk = await stream.next_chunk()
        assert first_chunk is not None and "event: job_status" in first_chunk
        keepalive_chunk = await stream.next_chunk()
        assert keepalive_chunk == ": keepalive\n\n"
        assert hub.is_watching
        assert hub.subscriber_count == 1

        # Envia http.disconnect e verifica liberação imediata do assinante e do watcher.
        await stream.disconnect()
        for _ in range(30):
            if not hub.is_watching and hub.subscriber_count == 0:
                break
            await asyncio.sleep(0.02)

        assert hub.subscriber_count == 0
        assert not hub.is_watching
        assert hub.watched_job_ids == frozenset()

    asyncio.run(_run())


def test_multiple_concurrent_subscribers_share_single_watcher_and_reused_readonly_connection(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Múltiplos assinantes no mesmo job_id compartilham 1 watcher e 1 conexão somente leitura."""

    async def _run() -> None:
        db = _make_db(tmp_path)
        source_id = _seed_source(db)
        repo = JobRepository(db)
        job, _ = repo.enqueue_job(source_id, "distill", {}, "idem-sse-shared")
        job_id = str(job["id"])

        readonly_opens = 0
        orig_open_ro = db.open_readonly_connection

        def _counting_open_ro() -> Any:
            nonlocal readonly_opens
            readonly_opens += 1
            return orig_open_ro()

        monkeypatch.setattr(db, "open_readonly_connection", _counting_open_ro)

        hub = JobEventHub(
            db,
            poll_interval=0.01,
            keepalive_interval=0.1,
            disconnect_check_interval=0.02,
        )

        status_queries = 0
        orig_batch_query = hub._repo.get_job_statuses_by_ids

        def _counting_batch_query(*args: Any, **kwargs: Any) -> dict[str, dict[str, Any]]:
            nonlocal status_queries
            status_queries += 1
            return orig_batch_query(*args, **kwargs)

        monkeypatch.setattr(hub._repo, "get_job_statuses_by_ids", _counting_batch_query)

        app = _make_app(db, hub)
        streams = [
            _AsgiSseStream(app, f"/v1/jobs/{job_id}/events", query_string="follow=true")
            for _ in range(3)
        ]
        await asyncio.gather(*(s.wait_started() for s in streams))
        assert all(s.status_code == 200 for s in streams)

        async def _drive_updates() -> None:
            for _ in range(50):
                if hub.subscriber_count == 3:
                    break
                await asyncio.sleep(0.01)
            assert hub.subscriber_count == 3
            assert hub.is_watching
            assert readonly_opens == 1

            # Aguarda tick inicial consumir _pending_refresh e valida ociosidade via data_version.
            await asyncio.sleep(0.04)
            queries_before_idle = status_queries
            await asyncio.sleep(0.15)
            assert status_queries == queries_before_idle
            assert readonly_opens == 1

            # Escreve 2 atualizações via conexão separada (simulando worker).
            repo.save_checkpoint(job_id, stage="extracting", work_done=1, work_total=2)
            await asyncio.sleep(0.05)
            repo.complete_job(job_id, final_state="succeeded")

        driver = asyncio.create_task(_drive_updates())
        raw_outputs = await asyncio.gather(*(s.read_all() for s in streams))
        await driver

        await asyncio.sleep(0.05)
        assert not hub.is_watching
        assert hub.subscriber_count == 0
        # Apenas 1 conexão somente leitura aberta para todo o ciclo de vida compartilhado.
        assert readonly_opens == 1

        for raw_text in raw_outputs:
            events = _parse_sse_events(raw_text)
            states = [ev["data"]["state"] for ev in events]
            assert states[0] == "queued"
            assert "extracting" in states
            assert states[-1] == "succeeded"

    asyncio.run(_run())
