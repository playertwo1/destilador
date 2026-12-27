"""Testes de integração para ingestão em lote, expansão multi-episódio RSS e destilação em lote."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from fastapi import FastAPI, Header, Request
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.jobs import JobRepository
from packages.storage.repositories import LensRepository
from services.api.app import create_app
from services.api.routes_ingest import create_ingest_router
from services.api.routes_jobs import create_jobs_router
from services.api.routes_sources_url import create_sources_url_router
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

TEST_TOKEN = "batch-test-token-123"


def _public_resolver(_host: str) -> list[str]:
    return ["93.184.216.34"]


def _make_srt(talk_num: int) -> bytes:
    return (
        f"1\n"
        f"00:00:01,000 --> 00:00:04,500\n"
        f"Palestra {talk_num}: arquitetura local-first e destilação com evidências.\n\n"
        f"2\n"
        f"00:00:05,000 --> 00:00:09,000\n"
        f"Decisão prática {talk_num}: usar fila SQLite FIFO com 1 job ativo por vez.\n"
    ).encode()


def _make_rss_xml(count: int) -> bytes:
    items_xml = "\n".join(
        f"""
        <item>
          <title>Episódio {i}</title>
          <guid>ep-guid-{i}</guid>
          <itunes:duration>00:10:0{i}</itunes:duration>
          <enclosure url="https://media.example.com/ep{i}.srt" type="application/x-subrip" />
        </item>
        """
        for i in range(1, count + 1)
    )
    return (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">'
        "<channel><title>Podcast Piloto</title>"
        f"{items_xml}"
        "</channel></rss>"
    ).encode()


def _build_batch_test_app(
    tmp_path: Path,
    *,
    rss_bodies: dict[str, bytes] | None = None,
) -> tuple[TestClient, Database, BlobStore]:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()
    LensRepository(db).seed_default_lenses()
    blobs = BlobStore(tmp_path / "blobs")

    def auth_dep(authorization: str | None = Header(default=None)) -> dict[str, str]:
        if authorization != f"Bearer {TEST_TOKEN}":
            raise DestiladorError(
                ErrorCode.UNAUTHORIZED,
                "Autenticação obrigatória.",
                status_code=401,
            )
        return {"id": "sess-batch-test"}

    def fake_rss_fetcher(url: str, max_bytes: int) -> tuple[str, bytes, dict[str, str]]:
        _ = max_bytes
        if rss_bodies and url in rss_bodies:
            return url, rss_bodies[url], {"content-type": "application/rss+xml"}
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            f"Feed não encontrado no mock: {url}",
            status_code=404,
        )

    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def handle_domain_error(_request: Request, exc: DestiladorError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={
                "error": {
                    "code": exc.code,
                    "message": exc.message,
                    "retryable": exc.retryable,
                }
            },
        )

    app.include_router(
        create_ingest_router(
            db=db,
            blobs=blobs,
            auth_dep=auth_dep,
            resolver=_public_resolver,
        )
    )
    app.include_router(
        create_sources_url_router(
            db=db,
            auth_dep=auth_dep,
            resolver=_public_resolver,
            rss_fetcher=fake_rss_fetcher,
        )
    )
    app.include_router(create_jobs_router(db=db, auth_dep=auth_dep))
    return TestClient(app), db, blobs


def _headers(extra: dict[str, str] | None = None) -> dict[str, str]:
    base = {"Authorization": f"Bearer {TEST_TOKEN}"}
    if extra:
        base.update(extra)
    return base


def test_batch_preflight_reports_ready_duplicates_and_unsupported(tmp_path: Path) -> None:
    client, _db, _blobs = _build_batch_test_app(tmp_path)

    # Cadastra uma URL pré-existente para testar detecção de duplicata no preflight em lote
    existing = client.post(
        "/v1/sources",
        headers=_headers(),
        json={
            "kind": "url",
            "url": "https://cdn.example.com/already.mp3",
            "title": "Já Cadastrada",
            "permission_confirmed": True,
        },
    )
    assert existing.status_code == 201
    existing_id = existing.json()["source_id"]

    res = client.post(
        "/v1/sources/preflight/batch",
        headers=_headers(),
        json={
            "language": "pt-BR",
            "permission_confirmed": True,
            "items": [
                {"kind": "subtitle", "filename": "talk_01.srt", "size_bytes": 1024},
                {"kind": "url", "url": "https://cdn.example.com/already.mp3"},
                {"kind": "url", "url": "https://cdn.example.com/new.mp3"},
                {"kind": "url", "url": "https://cdn.example.com/new.mp3"},
                {"kind": "url", "url": "https://restricted.example.com/watch?v=1"},
            ],
        },
    )
    assert res.status_code == 200
    body = res.json()
    assert body["total"] == 5
    assert body["supported_count"] == 4
    assert body["unsupported_count"] == 1
    assert body["duplicate_count"] == 2

    items = body["items"]
    assert items[0]["supported"] is True
    assert items[0]["requires_asr"] is False
    assert items[0]["duplicate"] is False

    assert items[1]["supported"] is True
    assert items[1]["duplicate"] is True
    assert items[1]["existing_source_id"] == existing_id

    assert items[2]["supported"] is True
    assert items[2]["duplicate"] is False

    assert items[3]["duplicate"] is True

    assert items[4]["supported"] is False
    assert "upload_file" in items[4]["alternatives"]


def test_batch_preflight_enforces_50_item_cap(tmp_path: Path) -> None:
    client, _db, _blobs = _build_batch_test_app(tmp_path)
    too_many = [{"kind": "subtitle", "filename": f"t{i}.srt"} for i in range(51)]
    res = client.post(
        "/v1/sources/preflight/batch",
        headers=_headers(),
        json={"permission_confirmed": True, "items": too_many},
    )
    assert res.status_code == 422


def test_batch_upload_10_talks_and_batch_distill_with_2_shared_lenses_fifo(
    tmp_path: Path,
    monkeypatch: Any,
) -> None:
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")
    client, db, _blobs = _build_batch_test_app(tmp_path)

    files = [
        ("files", (f"palestra_{i:02d}-gestao.srt", _make_srt(i), "application/x-subrip"))
        for i in range(1, 11)
    ]
    upload_res = client.post(
        "/v1/sources/upload/batch",
        headers=_headers(),
        data={"language": "pt-BR", "permission_confirmed": "true"},
        files=files,
    )
    assert upload_res.status_code == 201
    upload_body = upload_res.json()
    assert upload_body["total"] == 10
    assert upload_body["created_count"] == 10
    assert upload_body["duplicate_count"] == 0
    assert upload_body["error_count"] == 0
    source_ids = upload_body["source_ids"]
    assert len(source_ids) == 10
    # Títulos gerados automaticamente a partir dos nomes dos arquivos
    assert upload_body["items"][0]["title"] == "palestra 01 gestao"
    assert upload_body["items"][0]["status"] == "created"
    assert upload_body["items"][0]["asr_required"] is False

    # Dispara destilação em lote com 2 lentes compartilhadas
    distill_res = client.post(
        "/v1/sources/distill/batch",
        headers=_headers({"Idempotency-Key": "pilot-batch-1"}),
        json={
            "source_ids": source_ids,
            "lens_ids": ["technical", "practical"],
            "model_profile": "mock",
            "objective": "Piloto fechado com 10 palestras",
        },
    )
    assert distill_res.status_code == 202
    distill_body = distill_res.json()
    assert distill_body["total"] == 10
    assert distill_body["queued_count"] == 10
    assert distill_body["error_count"] == 0
    job_ids = distill_body["job_ids"]
    assert len(job_ids) == 10

    # Reenvio com mesmo Idempotency-Key retorna os mesmos job_ids (idempotente)
    retry_res = client.post(
        "/v1/sources/distill/batch",
        headers=_headers({"Idempotency-Key": "pilot-batch-1"}),
        json={
            "source_ids": source_ids,
            "lens_ids": ["technical", "practical"],
            "model_profile": "mock",
            "objective": "Piloto fechado com 10 palestras",
        },
    )
    assert retry_res.status_code == 202
    assert retry_res.json()["job_ids"] == job_ids

    # Worker executa todos os 10 jobs sequencialmente em ordem FIFO (1 ativo por vez)
    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path))
    executed_order: list[str] = []
    while True:
        job = engine.run_once(worker_id="worker-fifo")
        if job is None:
            break
        assert job["state"] == "succeeded"
        executed_order.append(job["id"])

    assert executed_order == job_ids


def test_batch_upload_partial_failure_duplicate_and_invalid(tmp_path: Path) -> None:
    client, _db, _blobs = _build_batch_test_app(tmp_path)

    # Primeiro upload válido para criar duplicata conhecida
    dup_bytes = _make_srt(99)
    first = client.post(
        "/v1/sources/upload",
        headers=_headers(),
        data={"title": "Original", "language": "pt-BR", "permission_confirmed": "true"},
        files={"file": ("original.srt", dup_bytes, "application/x-subrip")},
    )
    assert first.status_code == 201
    existing_source_id = first.json()["source_id"]

    # Lote misto: 1 válido + 1 duplicado + 1 inválido (HTML disfarçado)
    res = client.post(
        "/v1/sources/upload/batch",
        headers=_headers(),
        data={"language": "pt-BR", "permission_confirmed": "true"},
        files=[
            ("files", ("valido.srt", _make_srt(1), "application/x-subrip")),
            ("files", ("copia.srt", dup_bytes, "application/x-subrip")),
            ("files", ("malicioso.mp3", b"<html><script>alert(1)</script></html>", "audio/mpeg")),
        ],
    )
    assert res.status_code == 201
    body = res.json()
    assert body["total"] == 3
    assert body["created_count"] == 1
    assert body["duplicate_count"] == 1
    assert body["error_count"] == 1
    assert len(body["source_ids"]) == 1

    assert body["items"][0]["status"] == "created"
    assert body["items"][1]["status"] == "duplicate"
    assert body["items"][1]["existing_source_id"] == existing_source_id
    assert body["items"][2]["status"] == "error"
    assert body["items"][2]["error"]["code"] == ErrorCode.VALIDATION_ERROR


def test_batch_upload_requires_permission_and_auth_and_cap(tmp_path: Path) -> None:
    # Testa middleware de auth antecipada em create_app real
    real_app = create_app(data_dir=tmp_path / "app_data", bootstrap_token=TEST_TOKEN)
    real_client = TestClient(real_app)
    unauth = real_client.post(
        "/v1/sources/upload/batch",
        data={"permission_confirmed": "true"},
        files=[("files", ("a.srt", _make_srt(1), "application/x-subrip"))],
    )
    assert unauth.status_code == 401

    no_perm = real_client.post(
        "/v1/sources/upload/batch",
        headers=_headers(),
        data={"permission_confirmed": "false"},
        files=[("files", ("a.srt", _make_srt(1), "application/x-subrip"))],
    )
    assert no_perm.status_code == 422

    too_many = [("files", (f"f{i}.srt", _make_srt(i), "application/x-subrip")) for i in range(51)]
    over_cap = real_client.post(
        "/v1/sources/upload/batch",
        headers=_headers(),
        data={"permission_confirmed": "true"},
        files=too_many,
    )
    assert over_cap.status_code == 422


def test_batch_url_and_rss_multi_episode_expansion_and_partial_errors(tmp_path: Path) -> None:
    feed_url = "https://podcast.example.com/feed.xml"
    xxe_feed_url = "https://evil.example.com/xxe.xml"
    xxe_xml = (
        b'<?xml version="1.0"?><!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><rss/>'
    )
    client, _db, _blobs = _build_batch_test_app(
        tmp_path,
        rss_bodies={
            feed_url: _make_rss_xml(5),
            xxe_feed_url: xxe_xml,
        },
    )

    # Cadastra uma URL pré-existente
    pre = client.post(
        "/v1/sources",
        headers=_headers(),
        json={
            "kind": "url",
            "url": "https://cdn.example.com/dup.mp3",
            "title": "Duplicata Prévia",
            "permission_confirmed": True,
        },
    )
    assert pre.status_code == 201
    dup_id = pre.json()["source_id"]

    res = client.post(
        "/v1/sources/batch",
        headers=_headers(),
        json={
            "language": "pt-BR",
            "permission_confirmed": True,
            "max_episodes": 3,
            "items": [
                {"kind": "url", "url": "https://cdn.example.com/talk-1.mp3"},
                {"kind": "url", "url": "https://cdn.example.com/dup.mp3"},
                {"kind": "url", "url": "https://127.0.0.1/internal.mp3"},
                {"kind": "rss", "url": feed_url},
                {"kind": "rss", "url": xxe_feed_url},
            ],
        },
    )
    assert res.status_code == 201
    body = res.json()
    # 1 URL criada + 1 URL duplicada + 1 SSRF erro + 3 episódios RSS criados + 1 XXE erro = 7 itens
    assert body["created_count"] == 4
    assert body["duplicate_count"] == 1
    assert body["error_count"] == 2
    assert len(body["source_ids"]) == 4

    statuses = [item["status"] for item in body["items"]]
    assert statuses == ["created", "duplicate", "error", "created", "created", "created", "error"]
    assert body["items"][0]["title"] == "talk 1"
    assert body["items"][1]["existing_source_id"] == dup_id
    assert body["items"][2]["error"]["code"] == ErrorCode.FORBIDDEN
    assert [body["items"][i]["title"] for i in (3, 4, 5)] == [
        "Episódio 1",
        "Episódio 2",
        "Episódio 3",
    ]
    assert body["items"][6]["error"]["code"] == ErrorCode.VALIDATION_ERROR


def test_worker_rss_ingesting_expands_multiple_episodes_up_to_max_episodes(
    tmp_path: Path,
    monkeypatch: Any,
) -> None:
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")
    feed_url = "https://podcast.example.com/rss.xml"
    rss_xml = _make_rss_xml(4)

    def fake_fetch(url: str, max_bytes: int = 0) -> tuple[str, bytes, dict[str, str]]:
        _ = max_bytes
        if url == feed_url:
            return url, rss_xml, {"content-type": "application/rss+xml"}
        for idx in range(1, 5):
            if url == f"https://media.example.com/ep{idx}.srt":
                return url, _make_srt(idx), {"content-type": "application/x-subrip"}
        raise AssertionError(f"URL inesperada: {url}")

    monkeypatch.setattr("services.worker.main.safe_fetch_with_redirects", fake_fetch)
    monkeypatch.setattr(
        "services.worker.main.parse_rss_enclosures",
        lambda xml: __import__(
            "packages.providers.url_rss", fromlist=["parse_rss_enclosures"]
        ).parse_rss_enclosures(xml, resolver=_public_resolver),
    )

    client, db, _blobs = _build_batch_test_app(tmp_path)
    src_res = client.post(
        "/v1/sources",
        headers=_headers(),
        json={
            "kind": "rss",
            "url": feed_url,
            "title": "Podcast Completo",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
    )
    assert src_res.status_code == 201
    rss_source_id = src_res.json()["source_id"]

    job_repo = JobRepository(db)
    parent_job, _ = job_repo.enqueue_job(
        source_id=rss_source_id,
        kind="distill",
        params={"lens_ids": ["technical"], "model_profile": "mock", "max_episodes": 3},
        idempotency_key="rss-multi-job-1",
    )

    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path))
    processed_jobs: list[dict[str, Any]] = []
    while True:
        done = engine.run_once(worker_id="worker-rss")
        if done is None:
            break
        processed_jobs.append(done)

    # 1 job pai (episódio 1) + 2 jobs filhos (episódios 2 e 3) = 3 jobs no total
    assert len(processed_jobs) == 3
    assert processed_jobs[0]["id"] == parent_job["id"]
    assert all(j["state"] == "succeeded" for j in processed_jobs)
    assert processed_jobs[1]["parent_job_id"] == parent_job["id"]
    assert processed_jobs[2]["parent_job_id"] == parent_job["id"]


def test_batch_distill_partial_failure_does_not_abort_valid_sources(tmp_path: Path) -> None:
    client, _db, _blobs = _build_batch_test_app(tmp_path)
    up = client.post(
        "/v1/sources/upload",
        headers=_headers(),
        data={"title": "Fonte Válida", "language": "pt-BR", "permission_confirmed": "true"},
        files={"file": ("ok.srt", _make_srt(1), "application/x-subrip")},
    )
    assert up.status_code == 201
    valid_id = up.json()["source_id"]

    res = client.post(
        "/v1/sources/distill/batch",
        headers=_headers(),
        json={
            "source_ids": [valid_id, "source-inexistente-999"],
            "lens_ids": ["technical", "practical"],
            "model_profile": "mock",
        },
    )
    assert res.status_code == 202
    body = res.json()
    assert body["total"] == 2
    assert body["queued_count"] == 1
    assert body["error_count"] == 1
    assert len(body["job_ids"]) == 1
    assert body["items"][0]["status"] == "queued"
    assert body["items"][1]["status"] == "error"
    assert body["items"][1]["error"]["code"] == ErrorCode.NOT_FOUND


def test_worker_rss_retry_after_feed_prepend_uses_stable_child_keys_without_conflict(
    tmp_path: Path,
    monkeypatch: Any,
) -> None:
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")
    feed_url = "https://podcast.example.com/shift-rss.xml"
    fetch_state = {"feed_calls": 0, "ep1_failed_once": False}

    def _build_feed(ep_numbers: list[int]) -> bytes:
        items = []
        for idx in ep_numbers:
            items.append(
                f"""
                <item>
                  <title>Episódio {idx}</title>
                  <guid>ep-guid-{idx}</guid>
                  <enclosure
                    url="https://media.example.com/ep{idx}.srt"
                    type="application/x-subrip"
                    length="128"
                  />
                </item>
                """
            )
        return (
            '<?xml version="1.0" encoding="UTF-8"?>'
            "<rss version='2.0'><channel><title>Feed Shift</title>"
            + "".join(items)
            + "</channel></rss>"
        ).encode("utf-8")

    def fake_fetch(url: str, max_bytes: int = 0) -> tuple[str, bytes, dict[str, str]]:
        _ = max_bytes
        if url == feed_url:
            fetch_state["feed_calls"] += 1
            if fetch_state["feed_calls"] == 1:
                return url, _build_feed([1, 2, 3]), {"content-type": "application/rss+xml"}
            # Novo episódio 99 é inserido no topo antes do retry, deslocando 1, 2, 3!
            return url, _build_feed([99, 1, 2, 3]), {"content-type": "application/rss+xml"}
        if url == "https://media.example.com/ep1.srt" and not fetch_state["ep1_failed_once"]:
            fetch_state["ep1_failed_once"] = True
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Falha transitória simulada ao baixar episódio 1.",
                status_code=503,
                retryable=True,
            )
        for idx in (99, 1, 2, 3):
            if url == f"https://media.example.com/ep{idx}.srt":
                return url, _make_srt(idx), {"content-type": "application/x-subrip"}
        raise AssertionError(f"URL inesperada: {url}")

    monkeypatch.setattr("services.worker.main.safe_fetch_with_redirects", fake_fetch)
    monkeypatch.setattr(
        "services.worker.main.parse_rss_enclosures",
        lambda xml: __import__(
            "packages.providers.url_rss", fromlist=["parse_rss_enclosures"]
        ).parse_rss_enclosures(xml, resolver=_public_resolver),
    )

    client, db, _blobs = _build_batch_test_app(tmp_path)
    src_res = client.post(
        "/v1/sources",
        headers=_headers(),
        json={
            "kind": "rss",
            "url": feed_url,
            "title": "Podcast Shift",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
    )
    assert src_res.status_code == 201
    rss_source_id = src_res.json()["source_id"]

    job_repo = JobRepository(db)
    parent_job, _ = job_repo.enqueue_job(
        source_id=rss_source_id,
        kind="distill",
        params={"lens_ids": ["technical"], "model_profile": "mock", "max_episodes": 3},
        idempotency_key="rss-shift-parent-1",
    )

    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path))
    processed_jobs: list[dict[str, Any]] = []
    while True:
        done = engine.run_once(worker_id="worker-rss-shift")
        if done is None:
            break
        processed_jobs.append(done)

    assert processed_jobs
    assert processed_jobs[0]["id"] == parent_job["id"]
    assert processed_jobs[0]["state"] == "succeeded"
    assert all(j["state"] == "succeeded" for j in processed_jobs)

    # Nenhuma fonte filha órfã (toda fonte criada tem ao menos 1 job)
    with db.connect() as conn:
        orphan_rows = conn.execute(
            """
            SELECT s.id
            FROM sources s
            LEFT JOIN jobs j ON j.source_id = s.id
            WHERE s.deleted_at IS NULL AND j.id IS NULL
            """
        ).fetchall()
    assert orphan_rows == []


def test_worker_rss_retry_reuses_orphan_episode_source_without_job(
    tmp_path: Path,
    monkeypatch: Any,
) -> None:
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")
    feed_url = "https://podcast.example.com/orphan-rss.xml"
    rss_xml = _make_rss_xml(2)

    def fake_fetch(url: str, max_bytes: int = 0) -> tuple[str, bytes, dict[str, str]]:
        _ = max_bytes
        if url == feed_url:
            return url, rss_xml, {"content-type": "application/rss+xml"}
        for idx in (1, 2):
            if url == f"https://media.example.com/ep{idx}.srt":
                return url, _make_srt(idx), {"content-type": "application/x-subrip"}
        raise AssertionError(f"URL inesperada: {url}")

    monkeypatch.setattr("services.worker.main.safe_fetch_with_redirects", fake_fetch)
    monkeypatch.setattr(
        "services.worker.main.parse_rss_enclosures",
        lambda xml: __import__(
            "packages.providers.url_rss", fromlist=["parse_rss_enclosures"]
        ).parse_rss_enclosures(xml, resolver=_public_resolver),
    )

    client, db, _blobs = _build_batch_test_app(tmp_path)
    src_res = client.post(
        "/v1/sources",
        headers=_headers(),
        json={
            "kind": "rss",
            "url": feed_url,
            "title": "Podcast Órfão",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
    )
    assert src_res.status_code == 201
    rss_source_id = src_res.json()["source_id"]

    # Pré-insere a fonte do episódio 2 SEM job (simulando crash parcial anterior)
    orphan_ep2_id = "orphan-ep2-source-id"
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, canonical_url, external_id, title, duration_ms,
                language, permission_basis, created_at, deleted_at
            )
            VALUES (
                ?, 'url', ?, ?, 'Episódio 2', NULL, 'pt-BR',
                'user_confirmed', '2026-01-01T00:00:00Z', NULL
            )
            """,
            (orphan_ep2_id, "https://media.example.com/ep2.srt", "ep-guid-2"),
        )

    job_repo = JobRepository(db)
    parent_job, _ = job_repo.enqueue_job(
        source_id=rss_source_id,
        kind="distill",
        params={"lens_ids": ["technical"], "model_profile": "mock", "max_episodes": 2},
        idempotency_key="rss-orphan-parent-1",
    )

    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path))
    processed_jobs: list[dict[str, Any]] = []
    while True:
        done = engine.run_once(worker_id="worker-rss-orphan")
        if done is None:
            break
        processed_jobs.append(done)

    assert len(processed_jobs) == 2
    assert processed_jobs[0]["id"] == parent_job["id"]
    assert processed_jobs[1]["source_id"] == orphan_ep2_id
    assert all(j["state"] == "succeeded" for j in processed_jobs)
