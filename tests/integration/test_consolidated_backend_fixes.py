"""Consolidated backend tests covering Phase 3 API, storage, concurrency, and perf fixes."""

from __future__ import annotations

import asyncio
import math
import sqlite3
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from packages.domain.models import new_uuid, utc_now_iso
from packages.providers import url_rss
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import HighlightRepository, SettingsRepository
from packages.storage.search import (
    _retrieve_vector_candidates,
    search_library,
    upsert_embedding,
)
from services.api.app import create_app

_TOKEN = "tok-consolidated-backend-tests"


def _headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {_TOKEN}"}


def _make_app(tmp_path: Path) -> tuple[TestClient, Database, BlobStore]:
    data_dir = tmp_path / "data"
    app = create_app(data_dir=data_dir, bootstrap_token=_TOKEN)
    client = TestClient(app)
    db = Database(data_dir / "destilador.db")
    blobs = BlobStore(data_dir / "blobs")
    return client, db, blobs


def _seed_source_segments(
    db: Database,
    *,
    title: str,
    segments: list[tuple[int, int, str]],
    deleted: bool = False,
) -> tuple[str, str, list[str]]:
    now = utc_now_iso()
    source_id = new_uuid()
    transcript_id = new_uuid()
    seg_ids: list[str] = []
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, language, permission_basis, created_at, deleted_at
            )
            VALUES (?, 'audio', ?, 'pt-BR', 'own_content', ?, ?)
            """,
            (source_id, title, now, now if deleted else None),
        )
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, language, content_hash, created_at
            )
            VALUES (?, ?, 'human_caption', 'pt-BR', ?, ?)
            """,
            (transcript_id, source_id, f"hash-{transcript_id}", now),
        )
        for ordinal, (start_ms, end_ms, text) in enumerate(segments):
            seg_id = new_uuid()
            seg_ids.append(seg_id)
            conn.execute(
                """
                INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (seg_id, transcript_id, ordinal, start_ms, end_ms, text),
            )
    return source_id, transcript_id, seg_ids


def test_insights_list_vs_detail_field_contract(tmp_path: Path) -> None:
    client, db, _blobs = _make_app(tmp_path)
    source_id, tr_id, seg_ids = _seed_source_segments(
        db,
        title="Fonte Insights",
        segments=[(0, 5000, "SQLite WAL melhora leituras concorrentes.")],
    )
    insight_id = new_uuid()
    run_id = new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        lens_row = conn.execute("SELECT id, version FROM lenses LIMIT 1").fetchone()
        assert lens_row is not None
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version, provider, model,
                prompt_hash, status, created_at
            )
            VALUES (?, ?, ?, ?, ?, 'mock', 'mock', 'hash-xyz', 'succeeded', ?)
            """,
            (run_id, source_id, tr_id, lens_row["id"], lens_row["version"], now),
        )
        conn.execute(
            """
            INSERT INTO insights (
                id, run_id, kind, title, claim, support_kind, relevance, status, created_at
            )
            VALUES (?, ?, 'concept', 'Título Técnico', 'Corpo', 'direct', 0.9, 'valid', ?)
            """,
            (insight_id, run_id, now),
        )
        conn.execute(
            """
            INSERT INTO evidence (insight_id, segment_id, quote)
            VALUES (?, ?, 'SQLite WAL')
            """,
            (insight_id, seg_ids[0]),
        )

    list_res = client.get(f"/v1/sources/{source_id}/insights", headers=_headers())
    assert list_res.status_code == 200
    items = list_res.json()["items"]
    assert len(items) == 1
    assert "prompt_hash" not in items[0]
    assert "notes" not in items[0]
    assert len(items[0]["evidence"]) == 1

    detail_res = client.get(f"/v1/insights/{insight_id}", headers=_headers())
    assert detail_res.status_code == 200
    detail = detail_res.json()
    assert detail["prompt_hash"] == "hash-xyz"
    assert "notes" in detail
    assert len(detail["evidence"]) == 1


def test_integrations_return_403_when_disabled_and_501_when_enabled(tmp_path: Path) -> None:
    client, db, _blobs = _make_app(tmp_path)
    source_id, _tr_id, _segs = _seed_source_segments(
        db, title="Fonte Integração", segments=[(0, 1000, "Trecho")]
    )

    # Disabled by default -> 403
    res_preview_disabled = client.post(
        "/v1/integrations/lumen/preview",
        headers=_headers(),
        json={"source_id": source_id},
    )
    assert res_preview_disabled.status_code == 403

    # Enable integrations_enabled via SettingsRepository
    SettingsRepository(db).patch_settings({"integrations_enabled": True})

    res_preview = client.post(
        "/v1/integrations/lumen/preview",
        headers=_headers(),
        json={"source_id": source_id},
    )
    assert res_preview.status_code == 501
    assert res_preview.json()["error"]["code"] == "SERVICE_UNAVAILABLE"

    res_send = client.post(
        "/v1/integrations/segundamente/send",
        headers=_headers(),
        json={"source_id": source_id},
    )
    assert res_send.status_code == 501
    assert res_send.json()["error"]["code"] == "SERVICE_UNAVAILABLE"

    with db.connect() as conn:
        count = conn.execute("SELECT COUNT(*) FROM integration_events").fetchone()[0]
    assert count == 0


def test_highlights_patch_note_preserves_review_and_sql_filtering(tmp_path: Path) -> None:
    client, db, _blobs = _make_app(tmp_path)
    source_id, _tr_id, seg_ids = _seed_source_segments(
        db,
        title="Fonte Destaques",
        segments=[
            (0, 5000, "Primeiro segmento sobre arquitetura."),
            (5000, 10000, "Segundo segmento sobre revisão espaçada."),
        ],
    )

    # Create two tags and attach both to source_id
    t1 = client.post("/v1/tags", headers=_headers(), json={"name": "arquitetura"}).json()["id"]
    t2 = client.post("/v1/tags", headers=_headers(), json={"name": "revisao"}).json()["id"]
    with db.connect() as conn:
        conn.execute(
            "INSERT INTO source_tags (source_id, tag_id, added_at) VALUES (?, ?, ?)",
            (source_id, t1, utc_now_iso()),
        )
        conn.execute(
            "INSERT INTO source_tags (source_id, tag_id, added_at) VALUES (?, ?, ?)",
            (source_id, t2, utc_now_iso()),
        )

    # Create two highlights
    h1_res = client.post(
        f"/v1/sources/{source_id}/highlights",
        headers=_headers(),
        json={"segment_id": seg_ids[0], "note": "Nota inicial"},
    )
    assert h1_res.status_code == 201
    h1 = h1_res.json()

    h2_res = client.post(
        f"/v1/sources/{source_id}/highlights",
        headers=_headers(),
        json={"segment_id": seg_ids[1], "note": "Outro destaque"},
    )
    assert h2_res.status_code == 201
    h2 = h2_res.json()

    # Review h1 as mastered
    rev_res = client.post(
        f"/v1/highlights/{h1['id']}/review",
        headers=_headers(),
        json={"action": "mastered"},
    )
    assert rev_res.status_code == 200
    reviewed = rev_res.json()
    assert reviewed["review_status"] == "mastered"
    assert reviewed["review_count"] == 1
    last_rev = reviewed["last_reviewed_at"]

    # Non-destructive PATCH updates note and FTS without losing review history
    patch_res = client.patch(
        f"/v1/highlights/{h1['id']}",
        headers=_headers(),
        json={"note": "Nota atualizada especial_fts_token"},
    )
    assert patch_res.status_code == 200
    patched = patch_res.json()
    assert patched["note"] == "Nota atualizada especial_fts_token"
    assert patched["review_status"] == "mastered"
    assert patched["review_count"] == 1
    assert patched["last_reviewed_at"] == last_rev

    # Verify search_fts was updated
    with db.connect() as conn:
        fts_row = conn.execute(
            "SELECT entity_id FROM search_fts WHERE search_fts MATCH 'especial_fts_token'"
        ).fetchone()
    assert fts_row is not None
    assert fts_row["entity_id"] == h1["id"]

    # Clearing note via empty string sets note to None
    clear_res = client.patch(
        f"/v1/highlights/{h1['id']}",
        headers=_headers(),
        json={"note": "   "},
    )
    assert clear_res.status_code == 200
    assert clear_res.json()["note"] is None

    # Unknown highlight -> 404
    missing_res = client.patch(
        "/v1/highlights/nonexistent-id",
        headers=_headers(),
        json={"note": "x"},
    )
    assert missing_res.status_code == 404

    # Filter by review_status and repeated tag_ids query params
    mastered_list = client.get(
        f"/v1/highlights?review_status=mastered&tag_ids={t1}&tag_ids={t2}",
        headers=_headers(),
    )
    assert mastered_list.status_code == 200
    body = mastered_list.json()
    assert body["total"] == 1
    assert [item["id"] for item in body["items"]] == [h1["id"]]

    active_list = client.get(
        "/v1/highlights?review_status=active",
        headers=_headers(),
    )
    assert active_list.status_code == 200
    assert [item["id"] for item in active_list.json()["items"]] == [h2["id"]]

    # Verify review queue only returns active highlights
    repo = HighlightRepository(db)
    queue_items = repo.list_review_queue()
    assert len(queue_items) == 1
    assert [item["id"] for item in queue_items] == [h2["id"]]


def test_concurrent_source_url_post_serializes_duplicates(tmp_path: Path, monkeypatch: Any) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, db, _blobs = _make_app(tmp_path)
    payload = {
        "kind": "url",
        "url": "https://cdn.example.com/race-episode.mp3",
        "title": "Race Episode",
        "permission_confirmed": True,
    }

    def _submit(_: int) -> int:
        return client.post("/v1/sources", headers=_headers(), json=payload).status_code

    with ThreadPoolExecutor(max_workers=4) as executor:
        statuses = list(executor.map(_submit, range(4)))

    assert statuses.count(201) == 1
    assert statuses.count(409) == 3

    with db.connect() as conn:
        active_count = conn.execute(
            "SELECT COUNT(*) FROM sources WHERE canonical_url = ? AND deleted_at IS NULL",
            ("https://cdn.example.com/race-episode.mp3",),
        ).fetchone()[0]
    assert active_count == 1


def test_migration_0012_deduplicates_legacy_rows_and_allows_reimport_after_delete(
    tmp_path: Path,
) -> None:
    db_path = tmp_path / "legacy.sqlite"
    mig_dir = Path("packages/storage/migrations").resolve()
    # Apply only 0001..0011 first
    partial_dir = tmp_path / "migs_partial"
    partial_dir.mkdir()
    for sql_file in sorted(mig_dir.glob("*.sql")):
        if sql_file.name < "0012_":
            (partial_dir / sql_file.name).write_text(
                sql_file.read_text(encoding="utf-8"), encoding="utf-8"
            )

    db_pre = Database(db_path, migrations_dir=partial_dir)
    db_pre.migrate()

    with db_pre.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, canonical_url, language, permission_basis, created_at
            )
            VALUES
                ('s-old', 'url', 'Old', 'https://example.com/a.mp3', 'pt-BR', 'own_content',
                 '2025-01-01T00:00:00Z'),
                ('s-new', 'url', 'New', 'https://example.com/a.mp3', 'pt-BR', 'own_content',
                 '2025-01-02T00:00:00Z')
            """
        )

    # Now migrate all the way through 0014
    db_full = Database(db_path)
    db_full.migrate()

    with db_full.connect() as conn:
        rows = conn.execute(
            "SELECT id, deleted_at FROM sources WHERE canonical_url = ? ORDER BY created_at",
            ("https://example.com/a.mp3",),
        ).fetchall()
        assert rows[0]["id"] == "s-old"
        assert rows[0]["deleted_at"] is None
        assert rows[1]["id"] == "s-new"
        assert rows[1]["deleted_at"] is not None

        # Attempting another active insert with same canonical_url fails with IntegrityError
        with pytest.raises(sqlite3.IntegrityError):
            conn.execute(
                """
                INSERT INTO sources (
                    id, kind, title, canonical_url, language, permission_basis, created_at
                )
                VALUES ('s-dup', 'url', 'Dup', 'https://example.com/a.mp3',
                        'pt-BR', 'own_content', '2025-01-03T00:00:00Z')
                """
            )

        # Soft-deleting s-old allows re-importing the same canonical_url
        conn.execute("UPDATE sources SET deleted_at = '2025-01-04T00:00:00Z' WHERE id = 's-old'")
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, canonical_url, language, permission_basis, created_at
            )
            VALUES ('s-reimport', 'url', 'Reimport', 'https://example.com/a.mp3',
                    'pt-BR', 'own_content', '2025-01-05T00:00:00Z')
            """
        )


def test_cached_resolver_deduplicates_concurrent_lookups() -> None:
    calls = 0
    lock = threading.Lock()

    def _base(host: str) -> list[str]:
        nonlocal calls
        time.sleep(0.05)
        with lock:
            calls += 1
        return ["93.184.216.34"]

    cached = url_rss.make_cached_resolver(_base)
    with ThreadPoolExecutor(max_workers=6) as ex:
        results = list(ex.map(lambda _: cached("example.com"), range(6)))

    assert all(r == ["93.184.216.34"] for r in results)
    assert calls == 1


def test_pinned_async_http_pool_reuses_same_host_and_isolates_distinct_hosts() -> None:
    async def _run() -> None:
        async with url_rss.PinnedAsyncHttpPool() as pool:
            c1 = pool.get_client("https://feed-a.example.com/rss.xml")
            c2 = pool.get_client("https://feed-a.example.com/other.xml")
            c3 = pool.get_client("https://feed-b.example.com/rss.xml")
            assert c1 is c2
            assert c1 is not c3

    asyncio.run(_run())


def test_batch_rss_runs_concurrently_and_preserves_order(tmp_path: Path, monkeypatch: Any) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, _db, _blobs = _make_app(tmp_path)

    async def _fake_fetch(
        url: str,
        *,
        max_bytes: int = 5 * 1024 * 1024,
        timeout_s: float = 15.0,
        resolver: Any = None,
        pool: Any = None,
        **kwargs: Any,
    ) -> tuple[str, bytes, dict[str, str]]:
        _ = (max_bytes, timeout_s, resolver, pool, kwargs)
        await asyncio.sleep(0.15)
        feed_id = url.rsplit("/", 1)[-1]
        xml = (
            f"<rss><channel><title>Feed {feed_id}</title>"
            f"<item><title>Ep {feed_id}</title><guid>guid-{feed_id}</guid>"
            f"<enclosure url='https://cdn.example.com/{feed_id}.mp3' type='audio/mpeg'/>"
            "</item></channel></rss>"
        ).encode()
        return url, xml, {"content-type": "application/rss+xml"}

    monkeypatch.setattr(
        "services.api.routes_sources_url.safe_fetch_with_redirects_async", _fake_fetch
    )

    urls = [f"https://feeds.example.com/feed-{i}.xml" for i in range(4)]
    t0 = time.monotonic()
    res = client.post(
        "/v1/sources/batch",
        headers=_headers(),
        json={
            "permission_confirmed": True,
            "expand_rss": True,
            "items": [{"kind": "rss", "url": u} for u in urls],
        },
    )
    elapsed = time.monotonic() - t0
    assert res.status_code == 201
    body = res.json()
    assert body["created_count"] == 4, body
    assert [it["index"] for it in body["items"]] == [0, 1, 2, 3]
    # 4 * 0.15s = 0.60s serial; concurrent should finish well under 0.50s
    assert elapsed < 0.50


def test_vector_search_embeddings_source_id_and_single_stage_plan(tmp_path: Path) -> None:
    db = Database(tmp_path / "vec.sqlite")
    db.migrate()
    src_a, _tr_a, segs_a = _seed_source_segments(
        db, title="Alpha", segments=[(0, 3000, "SQLite WAL")]
    )
    src_b, _tr_b, segs_b = _seed_source_segments(
        db, title="Beta", segments=[(0, 3000, "Outro texto")]
    )

    upsert_embedding(
        db,
        entity_type="segment",
        entity_id=segs_a[0],
        vector=[1.0, 0.0, 0.0, 0.0],
        model_id="test-embed",
    )
    upsert_embedding(
        db,
        entity_type="segment",
        entity_id=segs_b[0],
        vector=[0.0, 1.0, 0.0, 0.0],
        model_id="test-embed",
    )

    with db.connect() as conn:
        row_a = conn.execute(
            "SELECT source_id FROM embeddings WHERE entity_id = ?", (segs_a[0],)
        ).fetchone()
        assert row_a is not None
        assert row_a["source_id"] == src_a

        # Check EXPLAIN QUERY PLAN for Stage 1 uses idx_embeddings_model_dim_source
        plan = conn.execute(
            "EXPLAIN QUERY PLAN "
            "SELECT e.entity_type, e.entity_id, e.source_id, e.vector_blob "
            "FROM embeddings e "
            "WHERE e.model_id = ? AND e.dimension = ? AND e.source_id IN (?)",
            ("test-embed", 4, src_a),
        ).fetchall()
        plan_text = " ".join(str(r["detail"]) for r in plan)
        assert "idx_embeddings_model_dim_source" in plan_text

        # Test >500 source scope calls _retrieve_vector_candidates only once
        scope_600 = [src_a] + [f"fake-src-{i}" for i in range(600)]
        with patch(
            "packages.storage.search._retrieve_vector_candidates",
            wraps=_retrieve_vector_candidates,
        ) as spy:
            res = search_library(
                db,
                "SQLite",
                vector_enabled=True,
                query_vector=[1.0, 0.0, 0.0, 0.0],
                embedding_model_id="test-embed",
                scope_source_ids=scope_600,
            )
            assert spy.call_count == 1
            assert len(res["hits"]) == 1
            assert res["hits"][0]["source_id"] == src_a

    # Verify numpy vs fallback parity via search_library
    res_default = search_library(
        db,
        "SQLite",
        vector_enabled=True,
        query_vector=[0.6, 0.8, 0.0, 0.0],
        embedding_model_id="test-embed",
    )
    with patch("packages.storage.search._np", None):
        res_fallback = search_library(
            db,
            "SQLite",
            vector_enabled=True,
            query_vector=[0.6, 0.8, 0.0, 0.0],
            embedding_model_id="test-embed",
        )
    hits_default = res_default["hits"]
    hits_fallback = res_fallback["hits"]
    assert len(hits_default) == len(hits_fallback) == 2
    assert [h["source_id"] for h in hits_default] == [h["source_id"] for h in hits_fallback]
    for hd, hf in zip(hits_default, hits_fallback, strict=True):
        assert math.isclose(hd["score"], hf["score"], rel_tol=1e-5)
