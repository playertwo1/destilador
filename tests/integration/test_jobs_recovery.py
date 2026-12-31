"""Testes de integração da fila persistente, recovery, cancelamento e SSE (AC-02, AC-08, AC-09)."""

from __future__ import annotations

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database
from packages.storage.jobs import PIPELINE_STAGES, JobRepository
from services.api.routes_jobs import create_jobs_router
from services.worker.engine import StageContext, WorkerEngine
from services.worker.main import main as worker_main


def _make_db(tmp_path: Path) -> Database:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    return db


def _seed_source(db: Database, source_id: str | None = None) -> str:
    sid = source_id or new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, canonical_url, external_id, title,
                duration_ms, language, permission_basis, created_at, deleted_at
            )
            VALUES (
                ?, 'local_file', NULL, NULL, 'Fonte Teste',
                60000, 'pt-BR', 'user_upload', ?, NULL
            )
            """,
            (sid, now),
        )
    return sid


def _seed_transcript(db: Database, source_id: str) -> str:
    tid = new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            )
            VALUES (?, ?, 'human_caption', NULL, NULL, 'pt-BR', 'hash-abc', 60000, '{}', ?)
            """,
            (tid, source_id, now),
        )
    return tid


def _make_test_app(db: Database) -> FastAPI:
    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def _handle_destilador_error(_request: object, exc: DestiladorError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": {"code": exc.code.value, "message": exc.message}},
        )

    def _fake_auth() -> dict[str, str]:
        return {"id": "sess-test"}

    app.include_router(create_jobs_router(db=db, auth_dep=_fake_auth))
    return app


def test_enqueue_idempotency_and_conflict(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)

    first, created_first = repo.enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"], "language": "pt-BR"},
        idempotency_key="idem-001",
    )
    second, created_second = repo.enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"language": "pt-BR", "lenses": ["technical"]},
        idempotency_key="idem-001",
    )

    assert created_first is True
    assert created_second is False
    assert first["id"] == second["id"]
    assert first["state"] == "queued"
    assert first["stage"] == "queued"
    assert first["attempts"] == 0

    with pytest.raises(DestiladorError) as exc_info:
        repo.enqueue_job(
            source_id=source_id,
            kind="distill",
            params={"lenses": ["critical"]},
            idempotency_key="idem-001",
        )
    assert exc_info.value.code == ErrorCode.CONFLICT
    assert exc_info.value.status_code == 409


def test_recovery_after_crash_resumes_from_checkpoint_without_duplication(tmp_path: Path) -> None:
    """AC-08: novo worker assume job com lease expirado sem repetir estágios concluídos."""
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(source_id, "distill", {"lenses": ["practical"]}, "idem-ac08")

    stage_calls: dict[str, int] = {stage: 0 for stage in PIPELINE_STAGES}
    crashed_once = False

    def _make_handler(stage: str):
        def _handler(ctx: StageContext) -> dict[str, object]:
            nonlocal crashed_once
            stage_calls[stage] += 1
            if stage == "extracting" and not crashed_once:
                crashed_once = True
                # Simula queda abrupta do processo no meio de extracting.
                raise SystemExit("simulated worker crash")
            return {f"{stage}_done": True}

        return _handler

    handlers = {stage: _make_handler(stage) for stage in PIPELINE_STAGES}
    engine_1 = WorkerEngine(db=db, stage_handlers=handlers, lease_seconds=30)

    with pytest.raises(SystemExit):
        engine_1.run_once(worker_id="worker-1")

    mid_job = repo.get_job(job["id"])
    assert mid_job is not None
    assert mid_job["state"] == "extracting"
    assert mid_job["completed_stages"] == ["ingesting", "transcribing", "segmenting"]
    assert stage_calls["ingesting"] == 1
    assert stage_calls["transcribing"] == 1
    assert stage_calls["segmenting"] == 1
    assert stage_calls["extracting"] == 1
    assert stage_calls["indexing"] == 0

    # Antes do lease expirar, outro worker não deve assumir o job.
    engine_2 = WorkerEngine(db=db, stage_handlers=handlers, lease_seconds=30)
    assert engine_2.run_once(worker_id="worker-2") is None

    # Força expiração do lease no SQLite para simular queda detectada.
    expired_ts = (datetime.now(UTC) - timedelta(seconds=60)).isoformat().replace("+00:00", "Z")
    with db.connect() as conn:
        conn.execute("UPDATE jobs SET lease_until = ? WHERE id = ?", (expired_ts, job["id"]))

    finished = engine_2.run_once(worker_id="worker-2")
    assert finished is not None
    assert finished["id"] == job["id"]
    assert finished["state"] == "succeeded"
    assert finished["attempts"] == 2
    assert finished["completed_stages"] == list(PIPELINE_STAGES)
    assert stage_calls["ingesting"] == 1
    assert stage_calls["transcribing"] == 1
    assert stage_calls["segmenting"] == 1
    assert stage_calls["indexing"] == 1
    # extracting foi interrompido antes do checkpoint final e reexecutado até concluir.
    assert stage_calls["extracting"] == 2


def test_cooperative_cancel_stops_pipeline_and_cleans_temp_dir(tmp_path: Path) -> None:
    """AC-09: cancelar job impede avanço, libera lease e remove temporários."""
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(source_id, "distill", {}, "idem-ac09")

    executed: list[str] = []

    def _ingesting(ctx: StageContext) -> dict[str, object]:
        executed.append("ingesting")
        temp_file = ctx.temp_dir / "partial.bin"
        temp_file.write_bytes(b"temporary")
        assert temp_file.exists()
        # Cancela cooperativamente durante ingesting.
        repo.request_cancel(ctx.job_id)
        return {"ingesting": "ok"}

    def _should_not_run(stage: str):
        def _handler(_ctx: StageContext) -> None:
            executed.append(stage)

        return _handler

    handlers = {
        "ingesting": _ingesting,
        "transcribing": _should_not_run("transcribing"),
        "segmenting": _should_not_run("segmenting"),
        "extracting": _should_not_run("extracting"),
        "indexing": _should_not_run("indexing"),
    }

    engine = WorkerEngine(db=db, stage_handlers=handlers)
    result = engine.run_once(worker_id="worker-cancel")

    assert result is not None
    assert result["state"] == "canceled"
    assert result["lease_until"] is None
    assert executed == ["ingesting"]
    assert not engine.job_temp_dir(job["id"]).exists()
    assert repo.heartbeat(job["id"]) is False


def test_existing_transcript_skips_asr_handler(tmp_path: Path) -> None:
    """AC-02: legenda já presente evita chamada ao handler de ASR."""
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    _seed_transcript(db, source_id)
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(source_id, "distill", {}, "idem-ac02")

    asr_calls = 0

    def _transcribing(_ctx: StageContext) -> dict[str, object]:
        nonlocal asr_calls
        asr_calls += 1
        return {"asr_called": True}

    engine = WorkerEngine(
        db=db,
        stage_handlers={"transcribing": _transcribing},
    )
    result = engine.run_once(worker_id="worker-asr")

    assert result is not None
    assert result["id"] == job["id"]
    assert result["state"] == "succeeded"
    assert asr_calls == 0
    assert result["checkpoint"]["asr_called"] is False
    assert result["checkpoint"]["transcribing_skipped"] is True


def test_retryable_vs_non_retryable_errors(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)

    # Erro retryable com sucesso na segunda tentativa.
    job_retry, _ = repo.enqueue_job(source_id, "distill", {"case": "retry"}, "idem-retry-ok")
    attempts_retry = 0
    sleeps: list[float] = []

    def _flaky(_ctx: StageContext) -> dict[str, object]:
        nonlocal attempts_retry
        attempts_retry += 1
        if attempts_retry < 2:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Falha temporária.",
                status_code=503,
                retryable=True,
            )
        return {"ok": True}

    engine_retry = WorkerEngine(
        db=db,
        stage_handlers={"extracting": _flaky},
        max_retries=2,
        sleep_fn=sleeps.append,
    )
    res_ok = engine_retry.run_once(worker_id="worker-retry")
    assert res_ok is not None
    assert res_ok["id"] == job_retry["id"]
    assert res_ok["state"] == "succeeded"
    assert attempts_retry == 2
    assert len(sleeps) == 1

    # Erro não transitório falha imediatamente sem sleep/retry.
    job_fail, _ = repo.enqueue_job(source_id, "distill", {"case": "fatal"}, "idem-fatal")
    attempts_fatal = 0
    sleeps_fatal: list[float] = []

    def _fatal(_ctx: StageContext) -> None:
        nonlocal attempts_fatal
        attempts_fatal += 1
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Erro permanente.",
            status_code=400,
            retryable=False,
        )

    engine_fatal = WorkerEngine(
        db=db,
        stage_handlers={"extracting": _fatal},
        max_retries=3,
        sleep_fn=sleeps_fatal.append,
    )
    res_fail = engine_fatal.run_once(worker_id="worker-fatal")
    assert res_fail is not None
    assert res_fail["id"] == job_fail["id"]
    assert res_fail["state"] == "failed"
    assert res_fail["error_code"] == ErrorCode.VALIDATION_ERROR.value
    assert attempts_fatal == 1
    assert sleeps_fatal == []


def test_jobs_api_routes_and_sse(tmp_path: Path) -> None:
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    app = _make_test_app(db)
    client = TestClient(app)

    # POST distill (idempotente)
    r1 = client.post(
        f"/v1/sources/{source_id}/distill",
        headers={"Idempotency-Key": "api-idem-1"},
        json={"kind": "distill", "params": {"lenses": ["technical"]}},
    )
    assert r1.status_code == 202
    body1 = r1.json()
    assert body1["state"] == "queued"
    assert body1["stage"] == "queued"
    assert body1["idempotency_key"] == "api-idem-1"
    job_id = body1["job_id"]

    r2 = client.post(
        f"/v1/sources/{source_id}/distill",
        headers={"Idempotency-Key": "api-idem-1"},
        json={"kind": "distill", "params": {"lenses": ["technical"]}},
    )
    assert r2.status_code == 202
    assert r2.json()["job_id"] == job_id

    # Conflito 409 com mesma chave e payload diferente.
    r_conflict = client.post(
        f"/v1/sources/{source_id}/distill",
        headers={"Idempotency-Key": "api-idem-1"},
        json={"kind": "distill", "params": {"lenses": ["critical"]}},
    )
    assert r_conflict.status_code == 409
    assert r_conflict.json()["error"]["code"] == ErrorCode.CONFLICT.value

    # GET /v1/jobs/{id}
    r_get = client.get(f"/v1/jobs/{job_id}")
    assert r_get.status_code == 200
    assert r_get.json()["job_id"] == job_id
    assert r_get.json()["can_retry"] is False

    # GET /v1/jobs/{id}/events (SSE + Last-Event-ID)
    r_sse = client.get(f"/v1/jobs/{job_id}/events", headers={"Last-Event-ID": "5"})
    assert r_sse.status_code == 200
    assert "text/event-stream" in r_sse.headers["content-type"]
    text = r_sse.text
    assert "id: 6\n" in text
    assert "event: job_status\n" in text
    data_line = next(line for line in text.splitlines() if line.startswith("data: "))
    sse_payload = json.loads(data_line.removeprefix("data: "))
    assert sse_payload["job_id"] == job_id
    assert sse_payload["state"] == "queued"

    # POST /v1/jobs/{id}/cancel
    r_cancel = client.post(f"/v1/jobs/{job_id}/cancel")
    assert r_cancel.status_code == 202
    assert r_cancel.json()["state"] == "canceled"
    assert r_cancel.json()["can_retry"] is True

    # POST /v1/jobs/{id}/retry
    r_retry = client.post(f"/v1/jobs/{job_id}/retry")
    assert r_retry.status_code == 202
    retried = r_retry.json()
    assert retried["job_id"] != job_id
    assert retried["parent_job_id"] == job_id
    assert retried["state"] == "queued"


def test_worker_cli_check_and_once(
    tmp_path: Path,
    capsys: pytest.CaptureFixture[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")
    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            ) VALUES (?, ?, 'human_caption', 'subtitle-parser', '1.0', 'pt', 'h1', 5000, '{}', ?)
            """,
            ("tr-cli-1", source_id, "2026-12-24T00:00:00+00:00"),
        )
        conn.execute(
            """
            INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
            VALUES (?, ?, 0, 0, 5000, 'Valide argumentos antes de executar pytest -q.')
            """,
            ("seg-cli-1", "tr-cli-1"),
        )
    JobRepository(db).enqueue_job(source_id, "distill", {"lens_ids": ["technical"]}, "cli-once-1")

    assert worker_main(["--check"]) == 0
    check_out = json.loads(capsys.readouterr().out)
    assert check_out["worker"] == "ok"

    assert worker_main(["--once", "--data-dir", str(tmp_path), "--worker-id", "cli-w1"]) == 0
    once_out = json.loads(capsys.readouterr().out)
    assert once_out["processed"] is True
    assert once_out["state"] == "succeeded"


def test_job_event_hub_multiplexes_subscribers_with_single_readonly_connection(
    tmp_path: Path,
) -> None:
    """Múltiplos assinantes no mesmo job compartilham um único watcher e conexão SQLite RO."""
    import asyncio

    from services.api.routes_jobs import JobEventHub

    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(source_id, "distill", {}, "hub-multiplex-1")
    job_id = job["id"]

    async def _run() -> None:
        hub = JobEventHub(db, repo, poll_interval_s=0.02, keepalive_interval_s=0.5)
        q1 = hub.subscribe(job_id)
        q2 = hub.subscribe(job_id)
        assert hub.subscriber_count(job_id) == 2
        assert hub.active_watcher_running

        # Aguarda primeira leitura inicial do watcher
        first1 = await asyncio.wait_for(q1.get(), timeout=1.0)
        first2 = await asyncio.wait_for(q2.get(), timeout=1.0)
        assert first1 is not None and first1["state"] == "queued"
        assert first2 is not None and first2["state"] == "queued"

        # Atualiza estado no SQLite e valida fan-out para ambos os assinantes
        repo.request_cancel(job_id)
        upd1 = await asyncio.wait_for(q1.get(), timeout=1.0)
        upd2 = await asyncio.wait_for(q2.get(), timeout=1.0)
        assert upd1 is not None and upd1["state"] == "canceled"
        assert upd2 is not None and upd2["state"] == "canceled"

        # Apenas uma conexão RO aberta ao longo de vários ticks
        assert hub.connection_open_count == 1

        hub.unsubscribe(job_id, q1)
        assert hub.subscriber_count(job_id) == 1
        assert hub.active_watcher_running

        hub.unsubscribe(job_id, q2)
        await asyncio.sleep(0.05)
        assert hub.subscriber_count(job_id) == 0
        assert hub.watched_job_count == 0
        assert not hub.active_watcher_running

    asyncio.run(_run())


def test_job_events_sse_emits_keepalive_and_stays_open_until_terminal(tmp_path: Path) -> None:
    """SSE com follow=true emite `: keepalive` e permanece aberto até estado terminal."""
    import threading
    import time

    from services.api.routes_jobs import JobEventHub

    db = _make_db(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(source_id, "distill", {}, "sse-keepalive-1")
    job_id = job["id"]

    hub = JobEventHub(db, repo, poll_interval_s=0.02, keepalive_interval_s=0.06)
    app = FastAPI()
    app.include_router(create_jobs_router(db=db, auth_dep=lambda: {"id": "sess"}, event_hub=hub))
    client = TestClient(app)

    def _finish_job_later() -> None:
        time.sleep(0.22)
        repo.request_cancel(job_id)

    worker_thread = threading.Thread(target=_finish_job_later, daemon=True)
    worker_thread.start()

    chunks: list[str] = []
    with client.stream("GET", f"/v1/jobs/{job_id}/events?follow=true") as resp:
        assert resp.status_code == 200
        for line in resp.iter_lines():
            chunks.append(line)

    worker_thread.join(timeout=2.0)
    full_body = "\n".join(chunks)
    assert ": keepalive" in full_body
    assert '"state": "queued"' in full_body
    assert '"state": "canceled"' in full_body
    assert hub.connection_open_count == 1
    assert hub.watched_job_count == 0
