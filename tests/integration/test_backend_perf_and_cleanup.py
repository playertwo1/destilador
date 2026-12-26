"""Testes de regressão para otimizações de performance, streaming, checkpoints e limpeza."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.exporter import create_export, resolve_export_file
from packages.providers.llm import MockLlmAdapter, OllamaLlmAdapter
from packages.providers.qa import answer_question
from packages.providers.url_rss import make_cached_resolver, parse_rss_enclosures
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.jobs import JobRepository
from packages.storage.repositories import (
    CollectionRepository,
    HighlightRepository,
    SourceRepository,
    TagRepository,
)
from packages.storage.search import (
    purge_deleted_source,
    search_library,
    upsert_embedding,
)
from services.api.app import create_app


def _auth_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def test_head_source_media_and_list_backups(tmp_path: Path) -> None:
    app = create_app(data_dir=tmp_path, bootstrap_token="tok-test-media-backups")
    client = TestClient(app)
    headers = _auth_headers("tok-test-media-backups")

    # Upload a minimal valid WAV file (RIFF + WAVE header)
    wav_bytes = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 32
    upload = client.post(
        "/v1/sources/upload",
        headers=headers,
        files={"file": ("sample.wav", wav_bytes, "audio/wav")},
        data={
            "title": "Sample WAV",
            "language": "pt-BR",
            "permission_confirmed": "true",
        },
    )
    assert upload.status_code == 201
    source_id = upload.json()["source_id"]

    head_ok = client.head(f"/v1/sources/{source_id}/media", headers=headers)
    assert head_ok.status_code == 200
    assert head_ok.headers["content-type"].startswith("audio/wav")
    assert head_ok.headers["content-length"] == str(len(wav_bytes))
    assert head_ok.content == b""

    head_missing = client.head("/v1/sources/does-not-exist/media", headers=headers)
    assert head_missing.status_code == 404

    # Create a backup and list it via GET /v1/backups
    bk_create = client.post("/v1/backups", headers=headers)
    assert bk_create.status_code == 201
    bk_list = client.get("/v1/backups", headers=headers)
    assert bk_list.status_code == 200
    items = bk_list.json()
    assert len(items) == 1
    assert items[0]["filename"].endswith(".sqlite")
    assert items[0]["db_sha256"] == bk_create.json()["db_sha256"]
    assert "path" not in items[0]


def test_qa_insufficient_evidence_persists_and_returns_scope_metadata(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    src = SourceRepository(db).create_source(
        kind="upload", title="Fonte Vazia", permission_basis="owner"
    )
    col = CollectionRepository(db).create_collection(name="Arquitetura")
    CollectionRepository(db).attach_sources(col["id"], [src["id"]])
    tag = TagRepository(db).create_tag(name="backend")
    TagRepository(db).attach_sources(tag["id"], [src["id"]])

    resp = answer_question(
        db,
        question="Qual a latência do pipeline?",
        llm=MockLlmAdapter(),
        collection_id=col["id"],
        tag_ids=[tag["id"]],
    )
    assert resp["status"] == "insufficient_evidence"
    assert resp["collection_id"] == col["id"]
    assert resp["tag_ids"] == [tag["id"]]

    with db.connect() as conn:
        row = conn.execute(
            "SELECT scope_json FROM qna_sessions WHERE id = ?",
            (resp["session_id"],),
        ).fetchone()
    assert row is not None
    scope = json.loads(row["scope_json"])
    assert scope["collection_id"] == col["id"]
    assert scope["tag_ids"] == [tag["id"]]


def test_purge_cleans_highlights_embeddings_exports_and_sidecars(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    blobs = BlobStore(tmp_path / "blobs")
    exports_dir = tmp_path / "exports"

    s1 = SourceRepository(db).create_source(
        kind="upload", title="Fonte 1", permission_basis="owner"
    )
    s2 = SourceRepository(db).create_source(
        kind="upload", title="Fonte 2", permission_basis="owner"
    )
    now = utc_now_iso()
    tr_id = new_uuid()
    seg_id = new_uuid()
    with db.connect() as conn:
        conn.execute(
            "INSERT INTO transcripts (id, source_id, method, language, content_hash, created_at) "
            "VALUES (?, ?, 'asr', 'pt-BR', 'hash-1', ?)",
            (tr_id, s1["id"], now),
        )
        conn.execute(
            "INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text) "
            "VALUES (?, ?, 0, 0, 2000, 'Segmento com evidência importante')",
            (seg_id, tr_id),
        )

    hl = HighlightRepository(db).create_highlight(
        source_id=s1["id"], segment_id=seg_id, note="Nota teste"
    )
    upsert_embedding(db, "highlight", hl["id"], "model-v1", [1.0, 0.0, 0.0])

    # Bundle export linking s1 and s2
    export_rec = create_export(
        db,
        exports_dir,
        scope_source_ids=[s1["id"], s2["id"]],
        fmt="md",
        filename_pattern="date_title_slug",
    )
    export_id = export_rec["export_id"]
    export_file, _media_type, _filename = resolve_export_file(db, exports_dir, export_id)
    sidecar_file = export_file.with_suffix(export_file.suffix + ".meta.json")
    assert export_file.is_file()
    assert sidecar_file.is_file()

    # Soft-deleting s1 blocks resolve_export_file for the bundle export
    with db.connect() as conn:
        conn.execute("UPDATE sources SET deleted_at = ? WHERE id = ?", (now, s1["id"]))
    with pytest.raises(DestiladorError) as exc_info:
        resolve_export_file(db, exports_dir, export_id)
    assert exc_info.value.code == ErrorCode.NOT_FOUND

    # Purge s1 removes highlight, highlight embedding, export row, export file & sidecar
    summary = purge_deleted_source(db, blobs, s1["id"], exports_dir=exports_dir)
    assert summary["highlights_removed"] == 1
    assert summary["exports_removed"] == 1
    assert summary["exports_files_deleted"] == 1
    assert not export_file.exists()
    assert not sidecar_file.exists()

    with db.connect() as conn:
        assert (
            conn.execute(
                "SELECT COUNT(*) FROM embeddings WHERE entity_type = 'highlight' AND entity_id = ?",
                (hl["id"],),
            ).fetchone()[0]
            == 0
        )
        assert (
            conn.execute(
                "SELECT COUNT(*) FROM export_sources WHERE export_id = ?",
                (export_id,),
            ).fetchone()[0]
            == 0
        )


def test_blob_store_put_file_and_promote_staged_file(tmp_path: Path) -> None:
    blobs = BlobStore(tmp_path / "blobs")
    payload = b"hello streaming blob store" * 200
    expected_sha = hashlib.sha256(payload).hexdigest()

    staged = blobs.staging_dir() / "upload.tmp"
    staged.write_bytes(payload)
    sha, rel, size = blobs.promote_staged_file(staged, sha256=expected_sha, ext=".mp3")
    assert sha == expected_sha
    assert size == len(payload)
    assert not staged.exists()
    assert blobs.get_path(rel).read_bytes() == payload

    src_file = tmp_path / "other.mp3"
    src_file.write_bytes(payload)
    sha2, rel2, size2 = blobs.put_file(src_file, ext=".mp3")
    assert (sha2, rel2, size2) == (sha, rel, size)


def test_cached_resolver_and_rss_max_episodes_cutoff() -> None:
    calls: list[str] = []

    def _counting_resolver(host: str) -> list[str]:
        calls.append(host)
        return ["93.184.216.34"]

    cached = make_cached_resolver(_counting_resolver)
    assert cached("cdn.example.com") == ["93.184.216.34"]
    assert cached("CDN.EXAMPLE.COM.") == ["93.184.216.34"]
    assert len(calls) == 1

    items_xml = "".join(
        f'<item><title>Ep {i}</title><enclosure url="https://host{i}.example.com/ep{i}.mp3" '
        f'type="audio/mpeg" /></item>'
        for i in range(10)
    )
    rss = f'<?xml version="1.0"?><rss><channel>{items_xml}</channel></rss>'.encode()
    rss_calls: list[str] = []
    episodes = parse_rss_enclosures(
        rss,
        resolver=lambda h: (rss_calls.append(h), ["93.184.216.34"])[1],
        max_episodes=2,
    )
    assert len(episodes) == 2
    assert len(rss_calls) == 2


def test_compact_asr_windows_checkpoint_and_cleanup(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    src = SourceRepository(db).create_source(
        kind="upload", title="ASR Job", permission_basis="owner"
    )
    repo = JobRepository(db)
    job, _ = repo.enqueue_job(
        source_id=src["id"],
        kind="distill",
        params={},
        idempotency_key="compact-asr-1",
    )
    claimed = repo.acquire_next_job(worker_id="w1")
    assert claimed is not None

    repo.save_asr_window(
        job["id"],
        window_index=0,
        offset_ms=0,
        segments=[{"start_ms": 0, "end_ms": 1000, "text": "olá"}],
    )
    repo.save_asr_window(
        job["id"],
        window_index=1,
        offset_ms=600_000,
        segments=[{"start_ms": 0, "end_ms": 1000, "text": "mundo"}],
    )
    loaded = repo.load_asr_windows(job["id"])
    assert len(loaded) == 2
    assert loaded[0][0] == 0
    assert loaded[1][1] == 600_000

    status = repo.get_job_status(job["id"])
    assert status is not None
    assert status["state"] == "queued"
    assert status["lease_owner"] == "w1"

    repo.complete_job(job["id"], final_state="succeeded")
    assert repo.load_asr_windows(job["id"]) == []


def test_binary_vector_search_and_legacy_json_fallback(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    s1 = SourceRepository(db).create_source(
        kind="upload", title="Alpha Topic", permission_basis="owner"
    )
    s2 = SourceRepository(db).create_source(
        kind="upload", title="Beta Legacy", permission_basis="owner"
    )
    upsert_embedding(db, "source", s1["id"], "embed-v1", [1.0, 0.0, 0.0])
    # Insert legacy JSON-only row without vector_blob
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO embeddings (
                id, entity_type, entity_id, model_id, dimension, vector_ref, created_at
            )
            VALUES (?, 'source', ?, 'embed-v1', 3, '[0.8,0.6,0.0]', ?)
            """,
            (new_uuid(), s2["id"], utc_now_iso()),
        )

    res = search_library(
        db,
        query="Alpha",
        vector_enabled=True,
        embedding_model_id="embed-v1",
        query_vector=[1.0, 0.0, 0.0],
        limit=10,
    )
    assert res["search_mode"] == "hybrid"
    hit_ids = [h["entity_id"] for h in res["hits"]]
    assert s1["id"] in hit_ids
    assert s2["id"] in hit_ids


def test_ollama_adapter_reuses_persistent_http_client() -> None:
    seen_clients: list[Any] = []

    def _handler(_request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            json={
                "message": {"content": '{"lens_key":"technical","items":[]}'},
                "prompt_eval_count": 3,
                "eval_count": 1,
            },
        )

    with OllamaLlmAdapter(transport=httpx.MockTransport(_handler)) as adapter:
        adapter.generate_json("sys", "usr1")
        seen_clients.append(adapter._client)
        adapter.generate_json("sys", "usr2")
        seen_clients.append(adapter._client)

    assert seen_clients[0] is seen_clients[1]
    assert adapter._client is None
