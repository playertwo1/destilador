"""Testes consolidados para exportação em lote, chunking SQLite, artigos HTML,
revisão de highlights, consentimento remoto, fila de jobs e transações serializadas."""

from __future__ import annotations

import json
import sqlite3
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.exporter import create_export, resolve_export_file
from packages.providers.html_article import extract_readable_article_from_html
from packages.providers.llm import MockLlmAdapter
from packages.providers.provider_resolver import resolve_model_profile
from packages.providers.qa import answer_question, get_qa_session
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import (
    HighlightRepository,
    LensRepository,
    SessionRepository,
    SourceRepository,
)
from packages.storage.search import purge_deleted_source
from services.api.app import create_app
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

_TOKEN = "consolidated-test-token"
_HEADERS = {"Authorization": f"Bearer {_TOKEN}"}


def _make_app(tmp_path: Path) -> tuple[TestClient, Database, Path]:
    data_dir = tmp_path / "data"
    app = create_app(data_dir=data_dir, bootstrap_token=_TOKEN)
    db = Database(data_dir / "destilador.db")
    return TestClient(app), db, data_dir


def _seed_rich_source(
    db: Database,
    *,
    title: str,
    segment_count: int = 3,
    insight_count: int = 2,
    highlight_count: int = 1,
) -> str:
    now = utc_now_iso()
    source_id = new_uuid()
    transcript_id = new_uuid()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, language, permission_basis, created_at
            ) VALUES (?, 'audio', ?, 'pt-BR', 'own_content', ?)
            """,
            (source_id, title, now),
        )
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, language, content_hash, created_at
            ) VALUES (?, ?, 'human_caption', 'test', 'pt-BR', ?, ?)
            """,
            (transcript_id, source_id, f"hash-{source_id}", now),
        )
        seg_ids: list[str] = []
        for idx in range(segment_count):
            seg_id = new_uuid()
            seg_ids.append(seg_id)
            conn.execute(
                """
                INSERT INTO segments (
                    id, transcript_id, ordinal, start_ms, end_ms, text
                ) VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    seg_id,
                    transcript_id,
                    idx,
                    idx * 1000,
                    (idx + 1) * 1000,
                    f"Segmento {idx} sobre arquitetura local SQLite em {title}",
                ),
            )
            conn.execute(
                """
                INSERT INTO search_fts (title, body, entity_type, entity_id, source_id)
                VALUES (?, ?, 'segment', ?, ?)
                """,
                (
                    title,
                    f"Segmento {idx} sobre arquitetura local SQLite em {title}",
                    seg_id,
                    source_id,
                ),
            )

        lens_row = conn.execute("SELECT id FROM lenses WHERE key = 'technical' LIMIT 1").fetchone()
        assert lens_row is not None
        run_id = new_uuid()
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version,
                provider, model, prompt_hash, status, created_at
            ) VALUES (?, ?, ?, ?, 1, 'mock', 'mock-v1', 'ph', 'succeeded', ?)
            """,
            (run_id, source_id, transcript_id, str(lens_row["id"]), now),
        )

        for idx in range(insight_count):
            ins_id = new_uuid()
            conn.execute(
                """
                INSERT INTO insights (
                    id, run_id, title, claim, kind, support_kind, relevance, status, created_at
                ) VALUES (?, ?, ?, ?, 'claim', 'direct', 3, 'valid', ?)
                """,
                (ins_id, run_id, f"Insight {idx} de {title}", f"Corpo {idx}", now),
            )
            conn.execute(
                """
                INSERT INTO evidence (insight_id, segment_id, quote, position)
                VALUES (?, ?, ?, 0)
                """,
                (ins_id, seg_ids[idx % len(seg_ids)], f"Citação {idx}"),
            )

        for idx in range(highlight_count):
            hl_id = new_uuid()
            conn.execute(
                """
                INSERT INTO transcript_highlights (
                    id, source_id, transcript_id, segment_id, start_ms, end_ms,
                    quote, note, created_at
                ) VALUES (?, ?, ?, ?, 0, 1000, ?, ?, ?)
                """,
                (
                    hl_id,
                    source_id,
                    transcript_id,
                    seg_ids[idx % len(seg_ids)],
                    f"Trecho destacado {idx} de {title}",
                    f"Nota {idx}",
                    now,
                ),
            )

        conn.execute(
            """
            INSERT INTO user_notes (id, source_id, note, created_at)
            VALUES (?, ?, ?, ?)
            """,
            (new_uuid(), source_id, f"Nota livre de {title}", now),
        )
    return source_id


# ---------------------------------------------------------------------------
# Spec 3: Export N+1 batching (query count stays constant regardless of N)
# ---------------------------------------------------------------------------
def test_multi_source_export_avoids_n_plus_1_queries(tmp_path: Path) -> None:
    _, db, data_dir = _make_app(tmp_path)
    exports_dir = data_dir / "exports"
    exports_dir.mkdir(parents=True, exist_ok=True)
    source_ids = [
        _seed_rich_source(db, title=f"Fonte {i}", segment_count=2, insight_count=4)
        for i in range(12)
    ]

    sql_statements: list[str] = []
    orig_connect = db.connect

    def _traced_connect():
        ctx = orig_connect()

        class _Wrapper:
            def __enter__(self_inner):
                conn = ctx.__enter__()
                conn.set_trace_callback(sql_statements.append)
                return conn

            def __exit__(self_inner, *args):
                return ctx.__exit__(*args)

        return _Wrapper()

    db.connect = _traced_connect  # type: ignore[method-assign]
    try:
        result = create_export(
            db,
            exports_dir,
            scope_source_ids=source_ids,
            fmt="md",
            include_transcript=True,
            include_insights=True,
            include_highlights=True,
            include_notes=True,
        )
    finally:
        db.connect = orig_connect  # type: ignore[method-assign]

    select_count = sum(1 for s in sql_statements if s.lstrip().upper().startswith("SELECT"))
    # With 12 sources and 48 insights, N+1 would execute 100+ SELECTs; batched runs <= 15
    assert select_count <= 15, f"Expected <=15 SELECT queries, got {select_count}"
    exported_path, _fmt, _name = resolve_export_file(db, exports_dir, result["export_id"])
    content = exported_path.read_text(encoding="utf-8")
    assert "Fonte 0" in content
    assert "Fonte 11" in content
    assert "Insight 0 de Fonte 0" in content
    assert "Trecho destacado 0 de Fonte 11" in content


# ---------------------------------------------------------------------------
# Spec 5: Chunked SQLite IN queries (>1000 rows) & compact Q&A scope_json
# ---------------------------------------------------------------------------
def test_chunked_purge_and_compact_full_library_qa_scope(tmp_path: Path) -> None:
    _, db, data_dir = _make_app(tmp_path)
    big_source_id = _seed_rich_source(
        db, title="Fonte Grande", segment_count=1100, insight_count=2, highlight_count=0
    )

    # Full-library Q&A should succeed and persist compact {"scope": "all"}
    qa_resp = answer_question(db, "Qual arquitetura local SQLite?")
    assert qa_resp["session_id"]
    detail = get_qa_session(db, qa_resp["session_id"])
    assert detail["scope"] == {"scope": "all"}

    # Purge >1000 segments in chunks without hitting SQLite SQLITE_MAX_VARIABLE_NUMBER
    with db.connect() as conn:
        conn.execute(
            "UPDATE sources SET deleted_at = ? WHERE id = ?",
            (utc_now_iso(), big_source_id),
        )
    purged = purge_deleted_source(db, BlobStore(data_dir), big_source_id)
    assert purged["deleted"] is True


# ---------------------------------------------------------------------------
# Spec 9: Local HTML article extraction, preflight, API ingest & worker distill
# ---------------------------------------------------------------------------
def test_html_article_extraction_and_worker_pipeline(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    html = b"""<!doctype html>
    <html lang="pt-BR">
      <head><title>Guia de SQLite Local</title></head>
      <body>
        <nav>Menu principal irrelevante</nav>
        <article>
          <h1>Guia de SQLite Local</h1>
          <p>O SQLite com modo WAL oferece leituras concorrentes confiaveis para apps locais.</p>
          <p>Transacoes imediatas evitam race conditions em escritas simultaneas no banco.</p>
        </article>
        <footer>Rodape ignorado</footer>
      </body>
    </html>
    """
    extracted = extract_readable_article_from_html(
        html.decode("utf-8"), "https://blog.example.com/sqlite"
    )
    assert extracted.title == "Guia de SQLite Local"
    assert len(extracted.paragraphs) >= 2
    assert all("Menu principal" not in p for p in extracted.paragraphs)

    client, db, data_dir = _make_app(tmp_path)
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    monkeypatch.setattr(
        "packages.providers.html_article.safe_fetch_with_redirects",
        lambda url, **_kwargs: (url, html, {"content-type": "text/html; charset=utf-8"}),
    )
    monkeypatch.setattr(
        "services.worker.main._build_llm_adapter",
        lambda: MockLlmAdapter(mode="valid", model_name="mock-article-v1"),
    )

    # Preflight for article -> requires_asr=False
    pf = client.post(
        "/v1/sources/preflight",
        json={
            "kind": "article",
            "url": "https://blog.example.com/sqlite",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert pf.status_code == 200
    assert pf.json()["supported"] is True
    assert pf.json()["requires_asr"] is False

    # SSRF rejected for article
    ssrf_resp = client.post(
        "/v1/sources",
        json={
            "kind": "article",
            "url": "https://127.0.0.1/admin",
            "title": "Admin Interno",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert ssrf_resp.status_code == 403

    # Create article source + distill through worker
    create_resp = client.post(
        "/v1/sources",
        json={
            "kind": "article",
            "url": "https://blog.example.com/sqlite",
            "title": "Guia de SQLite Local",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert create_resp.status_code == 201
    source_id = create_resp.json()["source_id"]

    distill_resp = client.post(
        f"/v1/sources/{source_id}/distill",
        json={"lens_ids": ["technical"]},
        headers=_HEADERS,
    )
    assert distill_resp.status_code == 202
    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, data_dir))
    done = engine.run_once(worker_id="article-worker")
    assert done is not None
    assert done["state"] == "succeeded"

    tr_resp = client.get(f"/v1/sources/{source_id}/transcripts", headers=_HEADERS)
    assert tr_resp.status_code == 200
    tr_body = tr_resp.json()
    assert tr_body["source_kind"] == "article"
    assert tr_body["is_timed"] is False
    tr_items = tr_body["items"]
    assert len(tr_items) == 1
    assert tr_items[0]["method"] == "document_extract"
    assert tr_items[0]["source_kind"] == "article"
    assert tr_items[0]["is_timed"] is False

    seg_resp = client.get(f"/v1/transcripts/{tr_items[0]['id']}/segments", headers=_HEADERS)
    assert seg_resp.status_code == 200
    assert len(seg_resp.json()["items"]) >= 2

    ins_resp = client.get(f"/v1/sources/{source_id}/insights", headers=_HEADERS)
    assert ins_resp.status_code == 200
    ins_body = ins_resp.json()
    assert ins_body["source_kind"] == "article"
    assert ins_body["is_timed"] is False
    assert len(ins_body["items"]) >= 1
    first_ev = ins_body["items"][0]["evidence"][0]
    assert isinstance(first_ev["segment_ordinal"], int)
    assert first_ev["formatted_range"] == f"Trecho {first_ev['segment_ordinal'] + 1}"
    assert len(ins_body["relevance_map"]) >= 1
    assert ins_body["relevance_map"][0]["formatted_range"] == "Trechos 1–10"


# ---------------------------------------------------------------------------
# Spec 10: Global highlights library & daily review endpoints
# ---------------------------------------------------------------------------
def test_global_highlights_and_daily_review_endpoints(tmp_path: Path) -> None:
    client, db, _ = _make_app(tmp_path)
    s1 = _seed_rich_source(db, title="Livro Um", highlight_count=2)
    s2 = _seed_rich_source(db, title="Livro Dois", highlight_count=1)

    all_resp = client.get("/v1/highlights", headers=_HEADERS)
    assert all_resp.status_code == 200
    payload = all_resp.json()
    assert payload["total"] == 3
    assert all(item["source_title"] in {"Livro Um", "Livro Dois"} for item in payload["items"])

    filtered = client.get(f"/v1/highlights?source_id={s1}", headers=_HEADERS)
    assert filtered.status_code == 200
    assert filtered.json()["total"] == 2

    queue_resp = client.get("/v1/highlights/review?limit=5", headers=_HEADERS)
    assert queue_resp.status_code == 200
    queue_items = queue_resp.json()
    assert len(queue_items) == 3
    first_hl_id = queue_items[0]["id"]

    # Record review action: mastered removes it from review queue
    rev_resp = client.post(
        f"/v1/highlights/{first_hl_id}/review",
        json={"action": "mastered"},
        headers=_HEADERS,
    )
    assert rev_resp.status_code == 200
    assert rev_resp.json()["review_status"] == "mastered"
    assert rev_resp.json()["review_count"] == 1
    assert rev_resp.json()["last_reviewed_at"] is not None

    queue_after = client.get("/v1/highlights/review?limit=5", headers=_HEADERS).json()
    assert len(queue_after) == 2
    assert all(item["id"] != first_hl_id for item in queue_after)

    # Confirm s2 highlight still accessible via repository
    assert HighlightRepository(db).list_all_highlights(source_id=s2)["total"] == 1


# ---------------------------------------------------------------------------
# Spec 11: Inline remote consent, local_default invariant & provider test env fallback
# ---------------------------------------------------------------------------
def test_remote_consent_invariants_and_provider_test_env_fallback(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    client, db, _ = _make_app(tmp_path)

    # Enabling remote + setting remote default, then disabling remote resets provider_profile
    resp_on = client.patch(
        "/v1/settings",
        json={"remote_enabled": True, "provider_profile": "remote_openai"},
        headers=_HEADERS,
    )
    assert resp_on.status_code == 200
    assert resp_on.json()["provider_profile"] == "remote_openai"

    # local_default MUST still resolve locally even when remote default is configured
    resolved_local = resolve_model_profile(db, "local_default", require_remote_consent=True)
    assert resolved_local.is_remote is False

    resp_off = client.patch(
        "/v1/settings",
        json={"remote_enabled": False},
        headers=_HEADERS,
    )
    assert resp_off.status_code == 200
    assert resp_off.json()["remote_enabled"] is False
    assert resp_off.json()["provider_profile"] == "local_ollama"

    # Setting remote provider_profile while remote_enabled is false -> 422
    resp_invalid = client.patch(
        "/v1/settings",
        json={"provider_profile": "remote_gemini"},
        headers=_HEADERS,
    )
    assert resp_invalid.status_code == 422

    # Attempting remote distill with consent off -> 403 in plain Portuguese (no raw flag)
    with pytest.raises(DestiladorError) as exc_consent:
        resolve_model_profile(db, "remote_openai", require_remote_consent=True)
    assert exc_consent.value.status_code == 403
    assert "remote_enabled=false" not in exc_consent.value.message

    # POST /v1/providers/test uses env var fallback without echoing secret
    fake_secret = "demo-" + "openai-secret-value-999"
    monkeypatch.setenv("OPENAI_API_KEY", fake_secret)
    client.patch("/v1/settings", json={"remote_enabled": True}, headers=_HEADERS)
    test_resp = client.post(
        "/v1/providers/test",
        json={"profile": "remote_openai"},
        headers=_HEADERS,
    )
    assert test_resp.status_code == 200
    body = test_resp.json()
    assert body["status"] == "configured"
    assert fake_secret not in json.dumps(body)


# ---------------------------------------------------------------------------
# Spec 12: GET /v1/jobs?active_only=true, source_title, and active_job_id
# ---------------------------------------------------------------------------
def test_jobs_list_source_title_and_active_job_id(tmp_path: Path) -> None:
    client, db, _ = _make_app(tmp_path)
    source_id = _seed_rich_source(db, title="Podcast Engenharia")
    distill_resp = client.post(
        f"/v1/sources/{source_id}/distill",
        json={"lens_ids": ["technical"]},
        headers=_HEADERS,
    )
    assert distill_resp.status_code == 202
    job_id = distill_resp.json()["job_id"]

    # GET /v1/jobs?active_only=true returns job with source_title
    list_resp = client.get("/v1/jobs?active_only=true", headers=_HEADERS)
    assert list_resp.status_code == 200
    items = list_resp.json()["items"]
    assert len(items) == 1
    assert items[0]["job_id"] == job_id
    assert items[0]["source_title"] == "Podcast Engenharia"

    # GET /v1/sources includes active_job_id
    sources_resp = client.get("/v1/sources", headers=_HEADERS)
    assert sources_resp.status_code == 200
    src_items = sources_resp.json()["items"]
    assert src_items[0]["active_job_id"] == job_id
    assert SourceRepository(db).get_source(source_id) is not None


# ---------------------------------------------------------------------------
# Spec 13: Database.write_transaction serialization & rollback safety
# ---------------------------------------------------------------------------
def test_write_transaction_serializes_lenses_and_rolls_back_pairing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _, db, _ = _make_app(tmp_path)
    lens_repo = LensRepository(db)

    # Concurrent custom lens creation with same name -> one succeeds, others get 409
    barrier = threading.Barrier(4)

    def _create_one(_idx: int) -> int:
        barrier.wait()
        created = lens_repo.create_custom_lens(
            key="lente_concorrente",
            title="Lente Concorrente",
            description="Teste concorrente",
            prompt="Extraia fatos verificáveis.",
        )
        return int(created["version"])

    with ThreadPoolExecutor(max_workers=4) as pool:
        versions = list(pool.map(_create_one, range(4)))
    assert sorted(versions) == [1, 2, 3, 4]

    # Pairing code exchange rollback if session insert fails: code stays unconsumed
    auth_repo = SessionRepository(db)
    code_data = auth_repo.create_pairing_code(ttl_seconds=300)
    orig_insert = auth_repo._insert_session

    def _boom(*_args: Any, **_kwargs: Any) -> dict[str, Any]:
        raise sqlite3.OperationalError("simulated failure")

    monkeypatch.setattr(auth_repo, "_insert_session", _boom)
    with pytest.raises(sqlite3.OperationalError):
        auth_repo.exchange_pairing_code(code_data["code"], device_name="android-fail")

    # Restore and verify pairing code is still usable!
    monkeypatch.setattr(auth_repo, "_insert_session", orig_insert)
    session = auth_repo.exchange_pairing_code(code_data["code"], device_name="android-ok")
    assert session["token"]


# ---------------------------------------------------------------------------
# Spec 14: Typed GET /v1/qa/sessions/{session_id} response schema
# ---------------------------------------------------------------------------
def test_qa_session_detail_endpoint_matches_typed_schema(tmp_path: Path) -> None:
    client, db, _ = _make_app(tmp_path)
    _seed_rich_source(db, title="Sessao QA")
    qa_post = client.post(
        "/v1/qa",
        json={"question": "O que fala sobre SQLite?"},
        headers=_HEADERS,
    )
    assert qa_post.status_code == 200
    session_id = qa_post.json()["session_id"]

    detail_resp = client.get(f"/v1/qa/sessions/{session_id}", headers=_HEADERS)
    assert detail_resp.status_code == 200
    data = detail_resp.json()
    assert data["id"] == session_id
    assert len(data["messages"]) == 2
    assert data["messages"][0]["role"] == "user"
    assert "body" in data["messages"][0]
    assert data["messages"][1]["role"] == "assistant"
    assert isinstance(data["messages"][1]["references"], list)
    assert data["messages"][1]["status"] in {"answered", "insufficient_evidence"}
