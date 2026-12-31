"""Testes consolidados: leitura de texto (Sol. 1), YouTube (Sol. 5) e ZIP em lote (Sol. 7)."""

from __future__ import annotations

import io
import json
import zipfile
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.exporter import create_export, resolve_export_file
from packages.providers.media_validator import preflight_check_with_canonical
from packages.providers.subtitles import SubtitleSegment, persist_subtitle_transcript
from packages.providers.url_rss import validate_safe_public_url
from packages.providers.youtube_captions import (
    ExtractedYoutubeTranscript,
    YoutubeCaptionTrack,
    fetch_youtube_captions,
    normalize_youtube_url,
    select_caption_track,
)
from packages.storage.db import Database
from packages.storage.repositories import (
    CollectionRepository,
    SettingsRepository,
    TagRepository,
)
from services.api.app import create_app
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

_PUBLIC_RESOLVER = lambda host: ["93.184.216.34"]  # noqa: E731


def _make_app_and_client(tmp_path: Path) -> tuple[Any, TestClient, Database, dict[str, str]]:
    data_dir = tmp_path / "data"
    token = "test-bootstrap-token-consolidated"
    app = create_app(data_dir=data_dir, bootstrap_token=token)
    client = TestClient(app)
    headers = {"Authorization": f"Bearer {token}"}
    db = Database(data_dir / "destilador.db")
    return app, client, db, headers


def _insert_source_with_transcript(
    db: Database,
    *,
    kind: str,
    title: str,
    method: str,
    segments: list[SubtitleSegment],
    with_insight: bool = False,
) -> tuple[str, str]:
    source_id = new_uuid()
    now = utc_now_iso()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, canonical_url, external_id, title, duration_ms,
                language, permission_basis, created_at, deleted_at
            )
            VALUES (?, ?, NULL, NULL, ?, ?, 'pt-BR', 'user_confirmed', ?, NULL)
            """,
            (
                source_id,
                kind,
                title,
                None if kind in ("document", "article") else 10_000,
                now,
            ),
        )
    tr = persist_subtitle_transcript(
        db=db,
        source_id=source_id,
        segments=segments,
        language="pt-BR",
        method=method,
        model_name="test-parser",
    )
    transcript_id = str(tr["transcript_id"])
    if with_insight:
        with db.connect() as conn:
            lens_row = conn.execute("SELECT id FROM lenses LIMIT 1").fetchone()
            assert lens_row is not None
            lens_id = str(lens_row["id"])
            seg_rows = conn.execute(
                "SELECT id, text FROM segments WHERE transcript_id = ? ORDER BY ordinal ASC",
                (transcript_id,),
            ).fetchall()
            run_id = new_uuid()
            insight_id = new_uuid()
            conn.execute(
                """
                INSERT INTO runs (
                    id, source_id, transcript_id, lens_id, lens_version,
                    provider, model, prompt_hash, status, created_at
                )
                VALUES (?, ?, ?, ?, 1, 'mock', 'mock-v1', 'hash', 'completed', ?)
                """,
                (run_id, source_id, transcript_id, lens_id, now),
            )
            conn.execute(
                """
                INSERT INTO insights (
                    id, run_id, title, claim, kind, support_kind, relevance,
                    action_json, status, created_at
                )
                VALUES (
                    ?, ?, 'Ponto-chave', 'Afirmação verificada', 'insight',
                    'direct', 3, NULL, 'valid', ?
                )
                """,
                (insight_id, run_id, now),
            )
            conn.execute(
                """
                INSERT INTO evidence (insight_id, segment_id, quote, position)
                VALUES (?, ?, ?, 0)
                """,
                (insight_id, str(seg_rows[0]["id"]), str(seg_rows[0]["text"])),
            )
    return source_id, transcript_id


# ---------------------------------------------------------------------------
# Solução 1: Modo de leitura de texto sensível à origem
# ---------------------------------------------------------------------------


def test_document_upload_sets_null_duration_and_non_timed_endpoints(tmp_path: Path) -> None:
    _, client, db, headers = _make_app_and_client(tmp_path)
    md_content = (
        b"# Arquitetura Local\n\nPrimeiro paragrafo tecnico.\n\nSegundo paragrafo importante.\n"
    )
    resp = client.post(
        "/v1/sources/upload",
        headers=headers,
        files={"file": ("guia.md", md_content, "text/markdown")},
        data={"title": "Guia Local", "language": "pt-BR", "permission_confirmed": "true"},
    )
    assert resp.status_code == 201, resp.text
    payload = resp.json()
    assert payload["duration_ms"] is None
    source_id = payload["source_id"]

    with db.connect() as conn:
        row = conn.execute(
            "SELECT kind, duration_ms FROM sources WHERE id = ?", (source_id,)
        ).fetchone()
        assert row is not None
        assert row["kind"] == "document"
        assert row["duration_ms"] is None
        tr_row = conn.execute(
            "SELECT method FROM transcripts WHERE source_id = ?", (source_id,)
        ).fetchone()
        assert tr_row is not None
        assert tr_row["method"] == "document_extract"

    tr_resp = client.get(f"/v1/sources/{source_id}/transcripts", headers=headers)
    assert tr_resp.status_code == 200
    tr_data = tr_resp.json()
    assert tr_data["source_kind"] == "document"
    assert tr_data["is_timed"] is False
    assert tr_data["items"][0]["is_timed"] is False


def test_insights_endpoint_section_buckets_for_non_timed_vs_timed(tmp_path: Path) -> None:
    _, client, db, headers = _make_app_and_client(tmp_path)
    doc_id, _ = _insert_source_with_transcript(
        db,
        kind="article",
        title="Artigo Web",
        method="document_extract",
        segments=[
            SubtitleSegment(ordinal=0, start_ms=0, end_ms=1000, text="Primeiro trecho do artigo."),
            SubtitleSegment(
                ordinal=1, start_ms=1000, end_ms=2000, text="Segundo trecho do artigo."
            ),
        ],
        with_insight=True,
    )
    res_doc = client.get(f"/v1/sources/{doc_id}/insights", headers=headers)
    assert res_doc.status_code == 200
    doc_data = res_doc.json()
    assert doc_data["source_kind"] == "article"
    assert doc_data["is_timed"] is False
    assert doc_data["items"][0]["evidence"][0]["segment_ordinal"] == 0
    assert doc_data["relevance_map"][0]["formatted_range"] == "Trechos 1–10"

    audio_id, _ = _insert_source_with_transcript(
        db,
        kind="subtitle",
        title="Episódio Áudio",
        method="human_caption",
        segments=[
            SubtitleSegment(ordinal=0, start_ms=5000, end_ms=12000, text="Fala no segundo cinco."),
        ],
        with_insight=True,
    )
    res_audio = client.get(f"/v1/sources/{audio_id}/insights", headers=headers)
    assert res_audio.status_code == 200
    audio_data = res_audio.json()
    assert audio_data["source_kind"] == "subtitle"
    assert audio_data["is_timed"] is True
    assert audio_data["relevance_map"][0]["formatted_range"] == "00:00–01:00"


# ---------------------------------------------------------------------------
# Solução 5: Adaptador nativo somente-legendas do YouTube
# ---------------------------------------------------------------------------


def test_youtube_url_normalization_and_ssrf_rejection() -> None:
    for raw in (
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
        "https://youtu.be/dQw4w9WgXcQ?si=abc",
        "https://www.youtube.com/shorts/dQw4w9WgXcQ",
        "https://m.youtube.com/live/dQw4w9WgXcQ",
    ):
        canonical, vid = normalize_youtube_url(raw)
        assert canonical == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        assert vid == "dQw4w9WgXcQ"

    with pytest.raises(DestiladorError) as exc_info:
        validate_safe_public_url(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            resolver=lambda host: ["127.0.0.1"],
        )
    assert exc_info.value.code == ErrorCode.FORBIDDEN


def test_youtube_caption_selection_prefers_human_and_language_order() -> None:
    tracks = [
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=1&lang=pt&kind=asr",
            language_code="pt",
            method="auto_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=1&lang=en",
            language_code="en",
            method="human_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=1&lang=es",
            language_code="es",
            method="human_caption",
        ),
    ]
    chosen = select_caption_track(tracks, preferred_languages=["pt", "en"])
    assert chosen.method == "human_caption"
    assert chosen.language_code == "en"

    auto_only = [
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=1&lang=en&kind=asr",
            language_code="en",
            method="auto_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=1&lang=pt-BR&kind=asr",
            language_code="pt-BR",
            method="auto_caption",
        ),
    ]
    chosen_auto = select_caption_track(auto_only, preferred_languages=["pt", "en"])
    assert chosen_auto.method == "auto_caption"
    assert chosen_auto.language_code == "pt-BR"


def test_youtube_fetch_captions_and_captionless_error() -> None:
    player_json = json.dumps(
        {
            "playabilityStatus": {"status": "OK"},
            "videoDetails": {"title": "Palestra Arquitetura Local"},
            "captions": {
                "playerCaptionsTracklistRenderer": {
                    "captionTracks": [
                        {
                            "baseUrl": "https://www.youtube.com/api/timedtext?v=abc12345678&lang=pt-BR",
                            "languageCode": "pt-BR",
                        }
                    ]
                }
            },
        }
    )
    html_page = (
        f"<html><script>var ytInitialPlayerResponse = {player_json};</script></html>".encode()
    )
    xml_caption = (
        b"<transcript>"
        b'<text start="0.5" dur="2.5">Bem-vindos &amp; ol&#225;.</text>'
        b'<text start="3.5" dur="3.0">Hoje falamos de arquitetura.</text>'
        b"</transcript>"
    )

    def _fake_fetcher(
        url: str, timeout_s: float, max_bytes: int
    ) -> tuple[int, dict[str, str], bytes]:
        if "timedtext" in url:
            return 200, {"content-type": "text/xml"}, xml_caption
        return 200, {"content-type": "text/html"}, html_page

    result = fetch_youtube_captions(
        "https://youtu.be/abc12345678",
        preferred_languages=["pt", "en"],
        resolver=_PUBLIC_RESOLVER,
        fetcher=_fake_fetcher,
    )
    assert result.video_id == "abc12345678"
    assert result.method == "human_caption"
    assert result.language == "pt-BR"
    assert len(result.segments) == 2
    assert result.segments[0].text == "Bem-vindos & olá."

    # Sem legendas públicas -> erro 422 com orientação upload_file / upload_subtitle
    no_cap_json = json.dumps(
        {"playabilityStatus": {"status": "OK"}, "videoDetails": {"title": "Sem Legenda"}}
    )
    no_cap_html = (
        f"<html><script>var ytInitialPlayerResponse = {no_cap_json};</script></html>".encode()
    )
    with pytest.raises(DestiladorError) as exc_info:
        fetch_youtube_captions(
            "https://youtu.be/abc12345678",
            resolver=_PUBLIC_RESOLVER,
            fetcher=lambda u, t, m: (200, {"content-type": "text/html"}, no_cap_html),
        )
    assert exc_info.value.status_code == 422
    assert "upload_file" in exc_info.value.alternatives
    assert "upload_subtitle" in exc_info.value.alternatives
    assert "upload_file" not in exc_info.value.message
    assert "upload_subtitle" not in exc_info.value.message


def test_youtube_api_preflight_dedup_settings_and_worker_skip_asr(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(
        "packages.providers.url_rss.socket.getaddrinfo",
        lambda *a, **k: [(2, 1, 6, "", ("93.184.216.34", 443))],
    )
    _, client, db, headers = _make_app_and_client(tmp_path)

    # Preflight YouTube -> supported=True, requires_asr=False
    pf, canonical = preflight_check_with_canonical(
        kind="youtube",
        url="https://youtu.be/dQw4w9WgXcQ",
        permission_confirmed=True,
        resolver=_PUBLIC_RESOLVER,
    )
    assert pf["supported"] is True
    assert pf["requires_asr"] is False
    assert canonical == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"

    # Settings youtube_preferred_languages (e provider mock para teste rápido offline)
    patch_resp = client.patch(
        "/v1/settings",
        headers=headers,
        json={"youtube_preferred_languages": ["en", "pt-BR"], "provider_profile": "mock"},
    )
    assert patch_resp.status_code == 200
    assert patch_resp.json()["youtube_preferred_languages"] == ["en", "pt-BR"]
    assert SettingsRepository(db).get_settings()["youtube_preferred_languages"] == ["en", "pt-BR"]

    # POST /v1/sources + deduplicação via youtu.be -> 409
    r1 = client.post(
        "/v1/sources",
        headers=headers,
        json={
            "kind": "youtube",
            "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "title": "Palestra YouTube",
            "permission_confirmed": True,
        },
    )
    assert r1.status_code == 201, r1.text
    source_id = r1.json()["source_id"]
    assert r1.json()["canonical_url"] == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"

    r2 = client.post(
        "/v1/sources",
        headers=headers,
        json={
            "kind": "youtube",
            "url": "https://youtu.be/dQw4w9WgXcQ",
            "title": "Palestra Duplicada",
            "permission_confirmed": True,
        },
    )
    assert r2.status_code == 409
    assert r2.json()["existing_source_id"] == source_id

    # Worker ingere legendas e pula etapa ASR
    fake_yt = ExtractedYoutubeTranscript(
        video_id="dQw4w9WgXcQ",
        canonical_url="https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        title="Palestra YouTube",
        language="en",
        method="human_caption",
        segments=[
            SubtitleSegment(ordinal=0, start_ms=0, end_ms=3000, text="First caption segment."),
            SubtitleSegment(ordinal=1, start_ms=3000, end_ms=6000, text="Second caption segment."),
        ],
        cleaned_text="First caption segment.\nSecond caption segment.",
    )
    monkeypatch.setattr(
        "packages.providers.youtube_captions.fetch_youtube_captions",
        lambda *args, **kwargs: fake_yt,
    )

    job_resp = client.post(
        f"/v1/sources/{source_id}/distill",
        headers=headers,
        json={"lenses": ["technical"]},
    )
    assert job_resp.status_code in (200, 201, 202), job_resp.text
    engine = WorkerEngine(db, stage_handlers=build_stage_handlers(db, tmp_path / "data"))
    outcome = engine.run_once()
    assert outcome is not None
    assert outcome["state"] == "succeeded"
    assert outcome["checkpoint"].get("transcribing_skipped") is True


# ---------------------------------------------------------------------------
# Solução 7: Exportação ZIP em lote com filtros de coleção e tags
# ---------------------------------------------------------------------------


def test_bulk_zip_export_collection_tags_dedup_and_soft_delete(tmp_path: Path) -> None:
    _, client, db, headers = _make_app_and_client(tmp_path)
    exports_dir = tmp_path / "data" / "exports"

    # Duas fontes com título idêntico para testar deduplicação de nomes no ZIP
    s1, _ = _insert_source_with_transcript(
        db,
        kind="document",
        title="Nota de Arquitetura",
        method="document_extract",
        segments=[SubtitleSegment(ordinal=0, start_ms=0, end_ms=1000, text="Conteudo fonte 1.")],
    )
    s2, _ = _insert_source_with_transcript(
        db,
        kind="document",
        title="Nota de Arquitetura",
        method="document_extract",
        segments=[SubtitleSegment(ordinal=0, start_ms=0, end_ms=1000, text="Conteudo fonte 2.")],
    )
    s3, _ = _insert_source_with_transcript(
        db,
        kind="document",
        title="Outra Nota",
        method="document_extract",
        segments=[SubtitleSegment(ordinal=0, start_ms=0, end_ms=1000, text="Conteudo fonte 3.")],
    )

    col_repo = CollectionRepository(db)
    col = col_repo.create_collection(name="Estudos Locais")
    col_repo.attach_sources(col["id"], [s1, s2])

    tag_repo = TagRepository(db)
    tag = tag_repo.create_tag(name="arquitetura")
    tag_repo.attach_sources(tag["id"], [s3])

    # 1) Exportação ZIP por collection_id via API
    resp = client.post(
        "/v1/exports",
        headers=headers,
        json={
            "collection_id": col["id"],
            "format": "zip",
            "markdown_preset": "obsidian",
            "filename_pattern": "title_slug",
            "include_transcript": True,
        },
    )
    assert resp.status_code == 201, resp.text
    meta = resp.json()
    assert meta["format"] == "zip"
    assert meta["source_count"] == 2
    assert meta["archive_entries"] == ["nota-de-arquitetura.md", "nota-de-arquitetura-2.md"]
    assert meta["suggested_filename"].endswith(".zip")
    assert "estudos-locais" in meta["suggested_filename"]

    # 2) Download ZIP retorna application/zip e entradas UTF-8 válidas
    dl = client.get(f"/v1/exports/{meta['export_id']}/download", headers=headers)
    assert dl.status_code == 200
    assert dl.headers["content-type"].startswith("application/zip")
    assert ".zip" in dl.headers["content-disposition"]

    with zipfile.ZipFile(io.BytesIO(dl.content), "r") as zf:
        assert zf.namelist() == ["nota-de-arquitetura.md", "nota-de-arquitetura-2.md"]
        first_md = zf.read("nota-de-arquitetura.md").decode("utf-8")
        second_md = zf.read("nota-de-arquitetura-2.md").decode("utf-8")
        assert "Conteudo fonte 1." in first_md
        assert "Conteudo fonte 2." in second_md
        assert first_md.startswith("---\n")

    # 3) Exportação ZIP por tag_ids
    tag_resp = client.post(
        "/v1/exports",
        headers=headers,
        json={"tag_ids": [tag["id"]], "format": "zip", "filename_pattern": "title_slug"},
    )
    assert tag_resp.status_code == 201
    assert tag_resp.json()["source_count"] == 1
    assert tag_resp.json()["archive_entries"] == ["outra-nota.md"]

    # 4) Escopo vazio retorna 422
    empty_resp = client.post(
        "/v1/exports",
        headers=headers,
        json={"tag_ids": ["tag-inexistente"], "format": "zip"},
    )
    assert empty_resp.status_code == 422

    # 5) Soft-delete de uma fonte vinculada invalida o download (404)
    with db.connect() as conn:
        conn.execute("UPDATE sources SET deleted_at = ? WHERE id = ?", (utc_now_iso(), s2))
    dl_after_delete = client.get(f"/v1/exports/{meta['export_id']}/download", headers=headers)
    assert dl_after_delete.status_code == 404

    # Verifica também resolve_export_file diretamente para o export de tag (ainda ativo)
    path, safe_name, media_type = resolve_export_file(db, exports_dir, tag_resp.json()["export_id"])
    assert path.is_file()
    assert safe_name.endswith(".zip")
    assert media_type == "application/zip"
    assert create_export is not None
