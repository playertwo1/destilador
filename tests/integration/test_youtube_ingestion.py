"""Testes de integração da ingestão nativa de legendas públicas do YouTube."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from packages.domain.errors import ErrorCode
from packages.providers.llm import MockLlmAdapter
from packages.storage.db import Database
from services.api.app import create_app
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

_TOKEN = "test-youtube-token"
_HEADERS = {"Authorization": f"Bearer {_TOKEN}"}


def _make_app(tmp_path: Path) -> tuple[TestClient, Database, Path]:
    data_dir = tmp_path / "data"
    app = create_app(data_dir=data_dir, bootstrap_token=_TOKEN)
    db = Database(data_dir / "destilador.db")
    return TestClient(app), db, data_dir


def _watch_html(player_response: dict[str, Any]) -> bytes:
    payload = json.dumps(player_response, ensure_ascii=False)
    return (
        "<!doctype html><html><head><title>YouTube</title></head><body>"
        f"<script>var ytInitialPlayerResponse = {payload};</script>"
        "</body></html>"
    ).encode()


def test_youtube_preflight_create_dedupe_and_batch(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, db, _ = _make_app(tmp_path)

    # Preflight exige confirmação de permissão
    pf_no_perm = client.post(
        "/v1/sources/preflight",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "permission_confirmed": False,
        },
        headers=_HEADERS,
    )
    assert pf_no_perm.status_code == 200
    assert pf_no_perm.json()["supported"] is False
    assert "confirm_permission" in pf_no_perm.json()["alternatives"]

    # Preflight válido para watch e youtu.be -> requires_asr=False
    for yt_url in (
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10",
        "https://youtu.be/dQw4w9WgXcQ?si=share",
        "https://www.youtube.com/shorts/dQw4w9WgXcQ",
        "https://www.youtube.com/live/dQw4w9WgXcQ",
    ):
        pf = client.post(
            "/v1/sources/preflight",
            json={
                "kind": "youtube",
                "url": yt_url,
                "permission_confirmed": True,
            },
            headers=_HEADERS,
        )
        assert pf.status_code == 200
        body = pf.json()
        assert body["supported"] is True
        assert body["requires_asr"] is False

    # Preflight rejeita playlist com alternativas de upload
    pf_playlist = client.post(
        "/v1/sources/preflight",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/playlist?list=PL123456",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert pf_playlist.status_code == 200
    assert pf_playlist.json()["supported"] is False
    assert "upload_file" in pf_playlist.json()["alternatives"]
    assert "upload_subtitle" in pf_playlist.json()["alternatives"]

    # Criação via youtu.be normaliza para watch URL e persiste video_id como external_id
    create_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://youtu.be/dQw4w9WgXcQ?t=42",
            "title": "Palestra de Arquitetura",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert create_resp.status_code == 201
    created = create_resp.json()
    assert created["kind"] == "youtube"
    assert created["canonical_url"] == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    assert created["external_id"] == "dQw4w9WgXcQ"
    source_id = created["source_id"]

    with db.connect() as conn:
        row = conn.execute(
            "SELECT canonical_url, external_id, kind FROM sources WHERE id = ?",
            (source_id,),
        ).fetchone()
    assert row is not None
    assert row["kind"] == "youtube"
    assert row["canonical_url"] == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    assert row["external_id"] == "dQw4w9WgXcQ"

    # Reenvio via shorts/watch retorna HTTP 409 CONFLICT com existing_source_id
    dup_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/shorts/dQw4w9WgXcQ",
            "title": "Mesmo vídeo",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert dup_resp.status_code == 409
    assert dup_resp.json()["error"]["code"] == ErrorCode.CONFLICT
    assert dup_resp.json()["existing_source_id"] == source_id

    # Lote com 1 existente, 1 novo e 1 duplicata intra-lote via youtu.be
    batch_resp = client.post(
        "/v1/sources/batch",
        json={
            "items": [
                {"kind": "youtube", "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ"},
                {"kind": "youtube", "url": "https://www.youtube.com/live/AbCdEfGhIjK"},
                {"kind": "youtube", "url": "https://youtu.be/AbCdEfGhIjK?si=dup"},
            ],
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert batch_resp.status_code == 201
    batch = batch_resp.json()
    assert batch["created_count"] == 1
    assert batch["duplicate_count"] == 2
    assert batch["error_count"] == 0
    assert batch["items"][0]["status"] == "duplicate"
    assert batch["items"][0]["existing_source_id"] == source_id
    assert batch["items"][1]["status"] == "created"
    assert batch["items"][1]["canonical_url"] == "https://www.youtube.com/watch?v=AbCdEfGhIjK"
    assert batch["items"][2]["status"] == "duplicate"
    assert batch["items"][2]["existing_source_id"] == batch["items"][1]["source_id"]


def test_settings_persist_youtube_preferred_languages(tmp_path: Path) -> None:
    client, _, _ = _make_app(tmp_path)

    initial = client.get("/v1/settings", headers=_HEADERS)
    assert initial.status_code == 200
    assert initial.json()["youtube_preferred_languages"] == ["pt-BR", "pt", "en"]

    patched = client.patch(
        "/v1/settings",
        json={"youtube_preferred_languages": ["es", "en-US", "es"]},
        headers=_HEADERS,
    )
    assert patched.status_code == 200
    assert patched.json()["youtube_preferred_languages"] == ["es", "en-US"]

    reloaded = client.get("/v1/settings", headers=_HEADERS)
    assert reloaded.status_code == 200
    assert reloaded.json()["youtube_preferred_languages"] == ["es", "en-US"]

    invalid = client.patch(
        "/v1/settings",
        json={"youtube_preferred_languages": ["   "]},
        headers=_HEADERS,
    )
    assert invalid.status_code == 422


def test_worker_ingests_youtube_captions_skips_asr_and_respects_settings(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, db, data_dir = _make_app(tmp_path)

    # Configura ordem preferida: es primeiro, depois en
    patch_resp = client.patch(
        "/v1/settings",
        json={"youtube_preferred_languages": ["es", "en"]},
        headers=_HEADERS,
    )
    assert patch_resp.status_code == 200

    player_response = {
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {"title": "Charla de Ingeniería"},
        "captions": {
            "playerCaptionsTracklistRenderer": {
                "captionTracks": [
                    {
                        "baseUrl": "https://www.youtube.com/api/timedtext?v=AbCdEfGhIjK&lang=en",
                        "languageCode": "en",
                        "vssId": ".en",
                    },
                    {
                        "baseUrl": "https://www.youtube.com/api/timedtext?v=AbCdEfGhIjK&lang=es",
                        "languageCode": "es",
                        "vssId": ".es",
                    },
                ]
            }
        },
    }
    html_bytes = _watch_html(player_response)
    es_xml = (
        b"<transcript>"
        b'<text start="0.0" dur="3.0">Bienvenidos a la charla de arquitectura.</text>'
        b'<text start="3.0" dur="4.0">Usamos colas locales y SQLite WAL.</text>'
        b"</transcript>"
    )
    en_xml = b'<transcript><text start="0.0" dur="3.0">Welcome to the talk.</text></transcript>'

    def _mock_safe_fetch(url: str, **_kwargs: Any) -> tuple[str, bytes, dict[str, str]]:
        if "lang=es" in url:
            return url, es_xml, {"content-type": "text/xml; charset=utf-8"}
        if "lang=en" in url:
            return url, en_xml, {"content-type": "text/xml; charset=utf-8"}
        return url, html_bytes, {"content-type": "text/html; charset=utf-8"}

    monkeypatch.setattr(
        "packages.providers.youtube_captions.safe_fetch_with_redirects", _mock_safe_fetch
    )
    monkeypatch.setattr(
        "services.worker.main._build_llm_adapter",
        lambda *_args, **_kwargs: MockLlmAdapter(mode="valid", model_name="mock-yt-v1"),
    )

    create_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://youtu.be/AbCdEfGhIjK",
            "title": "Charla de Ingeniería",
            "language": "es",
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
    done = engine.run_once(worker_id="yt-worker")
    assert done is not None
    assert done["state"] == "succeeded"
    assert done["checkpoint"]["transcribing_skipped"] is True
    assert done["checkpoint"]["asr_called"] is False

    tr_resp = client.get(f"/v1/sources/{source_id}/transcripts", headers=_HEADERS)
    assert tr_resp.status_code == 200
    tr_items = tr_resp.json()["items"]
    assert len(tr_items) == 1
    assert tr_items[0]["method"] == "human_caption"
    assert tr_items[0]["language"] == "es"

    seg_resp = client.get(f"/v1/transcripts/{tr_items[0]['id']}/segments", headers=_HEADERS)
    assert seg_resp.status_code == 200
    segs = seg_resp.json()["items"]
    assert len(segs) == 2
    assert "arquitectura" in segs[0]["text"]

    # Verifica snapshot blob persistido em media_assets
    with db.connect() as conn:
        asset = conn.execute(
            "SELECT safe_relative_path, mime FROM media_assets WHERE source_id = ?",
            (source_id,),
        ).fetchone()
    assert asset is not None
    assert asset["mime"] == "text/plain"
    snapshot_path = data_dir / "blobs" / str(asset["safe_relative_path"])
    assert snapshot_path.is_file()
    assert "Charla de Ingeniería" in snapshot_path.read_text(encoding="utf-8")


def test_worker_fails_cleanly_for_captionless_youtube_video_with_alternatives(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, db, data_dir = _make_app(tmp_path)

    no_caption_html = _watch_html(
        {
            "playabilityStatus": {"status": "OK"},
            "videoDetails": {"title": "Vídeo Sem Legendas"},
            "captions": {"playerCaptionsTracklistRenderer": {"captionTracks": []}},
        }
    )
    monkeypatch.setattr(
        "packages.providers.youtube_captions.safe_fetch_with_redirects",
        lambda url, **_kwargs: (url, no_caption_html, {"content-type": "text/html; charset=utf-8"}),
    )

    create_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=NoCap123456",
            "title": "Vídeo Sem Legendas",
            "language": "pt-BR",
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
    failed = engine.run_once(worker_id="yt-worker-nocap")
    assert failed is not None
    assert failed["state"] == "failed"
    assert failed["error_code"] == ErrorCode.SOURCE_UNSUPPORTED.value
    assert failed["checkpoint"]["alternatives"] == ["upload_file", "upload_subtitle"]
    assert "Traceback" not in str(failed["checkpoint"].get("error_message", ""))
    assert "legendas públicas" in str(failed["checkpoint"].get("error_message", "")).lower()
    assert "upload_file" not in str(failed["checkpoint"].get("error_message", ""))
    assert "upload_subtitle" not in str(failed["checkpoint"].get("error_message", ""))


def test_youtube_untitled_create_and_worker_title_backfill(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss._default_resolve",
        lambda _host: ["93.184.216.34"],
    )
    client, db, data_dir = _make_app(tmp_path)

    caption_xml = (
        b"<transcript>"
        b'<text start="0.0" dur="3.0">Arquitetura de sistemas resilientes.</text>'
        b"</transcript>"
    )

    def _make_html(video_title: str | None) -> bytes:
        video_details: dict[str, Any] = {}
        if video_title is not None:
            video_details["title"] = video_title
        return _watch_html(
            {
                "playabilityStatus": {"status": "OK"},
                "videoDetails": video_details,
                "captions": {
                    "playerCaptionsTracklistRenderer": {
                        "captionTracks": [
                            {
                                "baseUrl": "https://www.youtube.com/api/timedtext?v=Backfill123&lang=pt",
                                "languageCode": "pt",
                                "vssId": ".pt",
                            }
                        ]
                    }
                },
            }
        )

    titles_by_id: dict[str, str | None] = {
        "Backfill123": "Sistemas Distribuídos na Prática",
        "HostBack123": "Palestra de Observabilidade",
        "CustomTi123": "Título Real do Vídeo",
        "NoTitle1234": None,
    }

    def _mock_safe_fetch(url: str, **_kwargs: Any) -> tuple[str, bytes, dict[str, str]]:
        if "/api/timedtext" in url:
            return url, caption_xml, {"content-type": "text/xml; charset=utf-8"}
        for vid, title in titles_by_id.items():
            if vid in url:
                return url, _make_html(title), {"content-type": "text/html; charset=utf-8"}
        return url, _make_html(None), {"content-type": "text/html; charset=utf-8"}

    monkeypatch.setattr(
        "packages.providers.youtube_captions.safe_fetch_with_redirects",
        _mock_safe_fetch,
    )
    monkeypatch.setattr(
        "services.worker.main._build_llm_adapter",
        lambda *_args, **_kwargs: MockLlmAdapter(mode="valid", model_name="mock-yt-v1"),
    )

    # 1. Criação sem title usa fallback `YouTube <video_id>` e worker faz backfill + search_fts
    untitled_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=Backfill123",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert untitled_resp.status_code == 201
    assert untitled_resp.json()["title"] == "YouTube Backfill123"
    untitled_id = untitled_resp.json()["source_id"]

    # 2. Placeholder com hostname do YouTube também recebe backfill
    host_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://youtu.be/HostBack123",
            "title": "www.youtube.com",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert host_resp.status_code == 201
    host_id = host_resp.json()["source_id"]

    # 3. Título personalizado digitado pelo usuário é preservado
    custom_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=CustomTi123",
            "title": "Meu Título Personalizado",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert custom_resp.status_code == 201
    custom_id = custom_resp.json()["source_id"]

    # 4. Quando YouTube omite videoDetails.title, mantém o fallback `YouTube <video_id>`
    notitle_resp = client.post(
        "/v1/sources",
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=NoTitle1234",
            "title": "   ",
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=_HEADERS,
    )
    assert notitle_resp.status_code == 201
    assert notitle_resp.json()["title"] == "YouTube NoTitle1234"
    notitle_id = notitle_resp.json()["source_id"]

    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, data_dir))
    for sid in (untitled_id, host_id, custom_id, notitle_id):
        distill_resp = client.post(
            f"/v1/sources/{sid}/distill",
            json={"lens_ids": ["technical"]},
            headers=_HEADERS,
        )
        assert distill_resp.status_code == 202
        done = engine.run_once(worker_id="yt-backfill-worker")
        assert done is not None
        assert done["state"] == "succeeded"

    with db.connect() as conn:
        rows = {
            str(r["id"]): str(r["title"])
            for r in conn.execute("SELECT id, title FROM sources").fetchall()
        }
        fts_rows = {
            str(r["entity_id"]): str(r["title"])
            for r in conn.execute(
                "SELECT entity_id, title FROM search_fts WHERE entity_type = 'source'"
            ).fetchall()
        }

    assert rows[untitled_id] == "Sistemas Distribuídos na Prática"
    assert fts_rows[untitled_id] == "Sistemas Distribuídos na Prática"
    assert rows[host_id] == "Palestra de Observabilidade"
    assert fts_rows[host_id] == "Palestra de Observabilidade"
    assert rows[custom_id] == "Meu Título Personalizado"
    assert fts_rows[custom_id] == "Meu Título Personalizado"
    assert rows[notitle_id] == "YouTube NoTitle1234"
    assert fts_rows[notitle_id] == "YouTube NoTitle1234"

    # Busca FTS encontra a fonte pelo título real preenchido
    search_resp = client.post(
        "/v1/search",
        json={"query": "Observabilidade"},
        headers=_HEADERS,
    )
    assert search_resp.status_code == 200
    matched_source_ids = [item["source_id"] for item in search_resp.json()["hits"]]
    assert host_id in matched_source_ids
