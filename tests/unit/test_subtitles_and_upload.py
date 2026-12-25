"""Testes unitários e de integração para parser SRT/VTT, validador de mídia e rotas de ingestão."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI, Header, Request
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.media_validator import (
    preflight_check,
    stream_upload_to_tempfile,
    validate_filename_and_extension,
    validate_magic_bytes,
)
from packages.providers.subtitles import (
    parse_srt,
    parse_subtitles,
    parse_vtt,
    persist_subtitle_transcript,
)
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import SourceRepository
from services.api.routes_ingest import create_ingest_router

FIXTURES_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "f0"
TEST_TOKEN = "test-bearer-token-f1-ingest"


def _build_test_app(
    tmp_path: Path,
    *,
    max_upload_bytes: int = 2 * 1024 * 1024 * 1024,
) -> tuple[TestClient, Database, BlobStore]:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()
    blobs = BlobStore(tmp_path / "blobs")

    def auth_dep(authorization: str | None = Header(default=None)) -> dict[str, str]:
        if authorization != f"Bearer {TEST_TOKEN}":
            raise DestiladorError(
                ErrorCode.UNAUTHORIZED,
                "Autenticação obrigatória.",
                status_code=401,
            )
        return {"id": "sess-test"}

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
            max_upload_bytes=max_upload_bytes,
        )
    )
    return TestClient(app), db, blobs


def _auth_headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {TEST_TOKEN}"}


def test_parse_sample_pt_srt_preserves_exact_offsets() -> None:
    content = (FIXTURES_DIR / "sample_pt.srt").read_text(encoding="utf-8")
    segments = parse_srt(content)

    assert len(segments) == 3
    assert [(s.ordinal, s.start_ms, s.end_ms) for s in segments] == [
        (0, 3000, 11450),
        (1, 15450, 24200),
        (2, 25000, 33800),
    ]
    assert "três segundos de silêncio" in segments[0].text
    assert "pytest -q" in segments[2].text


def test_parse_sample_en_vtt_preserves_exact_offsets() -> None:
    content = (FIXTURES_DIR / "sample_en.vtt").read_text(encoding="utf-8")
    segments = parse_vtt(content)

    assert len(segments) == 3
    assert [(s.ordinal, s.start_ms, s.end_ms) for s in segments] == [
        (0, 500, 7800),
        (1, 8600, 16250),
        (2, 17050, 25100),
    ]
    assert "write-ahead logging" in segments[0].text
    assert "Reciprocal rank fusion" in segments[2].text


def test_parse_subtitles_strips_bom_and_html_tags_and_supports_short_vtt() -> None:
    srt_with_bom_and_tags = (
        "\ufeff1\r\n"
        "00:00:01,250 --> 00:00:04,500\r\n"
        "<i>Olá</i> <b>mundo</b>!\r\n"
    )
    srt_segments = parse_subtitles(srt_with_bom_and_tags, ".srt")
    assert len(srt_segments) == 1
    assert srt_segments[0].start_ms == 1250
    assert srt_segments[0].end_ms == 4500
    assert srt_segments[0].text == "Olá mundo!"

    vtt_short = (
        "\ufeffWEBVTT\n\n"
        "NOTE comentário ignorado\n\n"
        "00:10.000 --> 00:15.250 align:start\n"
        "<c.highlight>Curto</c> &amp; direto\n"
    )
    vtt_segments = parse_subtitles(vtt_short, "vtt")
    assert len(vtt_segments) == 1
    assert vtt_segments[0].start_ms == 10000
    assert vtt_segments[0].end_ms == 15250
    assert vtt_segments[0].text == "Curto & direto"


def test_parse_subtitles_preserves_literal_angle_brackets_and_checks_order_m12() -> None:
    srt_literal = (
        "1\n"
        "00:00:01,000 --> 00:00:03,000\n"
        "<i>Execute</i> git clone <url> e use Vec<String> com a<b and c>d\n"
    )
    segments = parse_srt(srt_literal)
    assert len(segments) == 1
    assert segments[0].text == "Execute git clone <url> e use Vec<String> com a<b and c>d"

    vtt_inline_ts = (
        "WEBVTT\n\n"
        "00:00:01.000 --> 00:00:04.000\n"
        "hello<00:00:01.500> world com a<b and c>d e git clone <url>\n"
    )
    vtt_segments = parse_vtt(vtt_inline_ts)
    assert len(vtt_segments) == 1
    assert vtt_segments[0].text == "hello world com a<b and c>d e git clone <url>"

    srt_out_of_order = (
        "1\n"
        "00:00:05,000 --> 00:00:08,000\n"
        "Primeiro\n\n"
        "2\n"
        "00:00:02,000 --> 00:00:04,000\n"
        "Regressivo\n"
    )
    with pytest.raises(DestiladorError) as exc_info:
        parse_srt(srt_out_of_order)
    assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_info.value.status_code == 422

    vtt_out_of_order = (
        "WEBVTT\n\n"
        "00:10.000 --> 00:12.000\n"
        "Primeiro\n\n"
        "00:05.000 --> 00:08.000\n"
        "Regressivo\n"
    )
    with pytest.raises(DestiladorError) as exc_vtt:
        parse_vtt(vtt_out_of_order)
    assert exc_vtt.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_vtt.value.status_code == 422


@pytest.mark.parametrize(
    ("fmt", "bad_text"),
    [
        ("srt", ""),
        ("srt", "   \n\n "),
        ("srt", "1\n00:00:10,000 --> 00:00:05,000\nInvertido"),
        ("srt", "1\n00:00:01.000 --> 00:00:02.000\nSeparador errado"),
        ("srt", "bloco sem timestamp"),
        ("vtt", ""),
        ("vtt", "00:00:01.000 --> 00:00:02.000\nSem cabeçalho"),
        ("vtt", "WEBVTT\n\n00:05.000 --> 00:05.000\nDuração zero"),
        ("ass", "1\n00:00:01,000 --> 00:00:02,000\nFormato não suportado"),
    ],
)
def test_parse_subtitles_rejects_invalid_inputs(fmt: str, bad_text: str) -> None:
    with pytest.raises(DestiladorError) as exc_info:
        parse_subtitles(bad_text, fmt)
    assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_info.value.status_code == 422


def test_persist_subtitle_transcript_atomic(tmp_path: Path) -> None:
    db = Database(tmp_path / "db.sqlite")
    db.migrate()
    src = SourceRepository(db).create_source(
        kind="subtitle",
        title="Legenda PT",
        permission_basis="user_confirmed",
        language="pt",
    )
    segments = parse_srt((FIXTURES_DIR / "sample_pt.srt").read_text(encoding="utf-8"))
    result = persist_subtitle_transcript(db, src["id"], segments, language="pt")

    assert result["method"] == "human_caption"
    assert result["duration_ms"] == 33800
    assert result["segment_count"] == 3
    assert result["asr_skipped"] is True
    assert len(result["content_hash"]) == 64

    with db.connect() as conn:
        count = conn.execute(
            "SELECT COUNT(*) AS c FROM segments WHERE transcript_id = ?",
            (result["transcript_id"],),
        ).fetchone()["c"]
    assert count == 3


def test_media_validator_magic_bytes_and_forbidden_extensions() -> None:
    assert validate_magic_bytes(b"ID3\x04\x00\x00\x00\x00\x00\x00", ".mp3") == "audio/mpeg"
    assert validate_magic_bytes(b"\x00\x00\x00\x18ftypmp42\x00\x00", ".mp4") == "video/mp4"
    assert validate_magic_bytes(b"\x00\x00\x00\x18ftypM4A \x00\x00", ".m4a") == "audio/mp4"
    assert validate_magic_bytes(b"RIFF\x24\x00\x00\x00WAVEfmt ", ".wav") == "audio/wav"
    assert validate_magic_bytes(b"OggS\x00\x02\x00\x00", ".ogg") == "audio/ogg"
    assert validate_magic_bytes(b"\x1a\x45\xdf\xa3\x9f\x42", ".webm") == "video/webm"

    for bad_name in ("virus.exe", "run.bat", "script.ps1", "x.sh", "a.zip", "p.html", "../a.mp3"):
        with pytest.raises(DestiladorError) as exc_info:
            validate_filename_and_extension(bad_name)
        assert exc_info.value.status_code == 422

    for spoof in (b"<html><script>alert(1)</script></html>", b"MZ\x90\x00\x03\x00"):
        with pytest.raises(DestiladorError) as exc_info:
            validate_magic_bytes(spoof, ".mp3")
        assert exc_info.value.status_code == 422


def test_preflight_check_rules() -> None:
    no_perm = preflight_check(
        kind="file",
        filename="aula.mp3",
        size_bytes=1024,
        language="pt",
        permission_confirmed=False,
    )
    assert no_perm["supported"] is False
    assert no_perm["warnings"]

    http_url = preflight_check(
        kind="url",
        url="http://example.com/video.mp4",
        language="pt",
        permission_confirmed=True,
    )
    assert http_url["supported"] is False
    assert "upload_file" in http_url["alternatives"]
    assert "upload_subtitle" in http_url["alternatives"]

    https_url = preflight_check(
        kind="url",
        url="https://example.com/video.mp4",
        language="pt",
        permission_confirmed=True,
        resolver=lambda _host: ["93.184.216.34"],
    )
    assert https_url["supported"] is True
    assert https_url["requires_asr"] is True

    unsupported_url = preflight_check(
        kind="url",
        url="https://example.com/members/page",
        language="pt",
        permission_confirmed=True,
        resolver=lambda _host: ["93.184.216.34"],
    )
    assert unsupported_url["supported"] is False
    assert "upload_subtitle" in unsupported_url["alternatives"]

    ssrf_url = preflight_check(
        kind="url",
        url="https://127.0.0.1/video.mp4",
        language="pt",
        permission_confirmed=True,
        resolver=lambda _host: ["127.0.0.1"],
    )
    assert ssrf_url["supported"] is False

    rss_url = preflight_check(
        kind="rss",
        url="https://podcasts.example.com/feed.xml",
        language="pt",
        permission_confirmed=True,
        resolver=lambda _host: ["93.184.216.34"],
    )
    assert rss_url["supported"] is True

    srt_ok = preflight_check(
        kind="file",
        filename="legenda.srt",
        size_bytes=512,
        language="pt",
        permission_confirmed=True,
    )
    assert srt_ok["supported"] is True
    assert srt_ok["requires_asr"] is False

    mp3_ok = preflight_check(
        kind="file",
        filename="aula.mp3",
        size_bytes=512,
        language="pt",
        permission_confirmed=True,
    )
    assert mp3_ok["supported"] is True
    assert mp3_ok["requires_asr"] is True

    oversized = preflight_check(
        kind="file",
        filename="gigante.mp4",
        size_bytes=2048,
        language="pt",
        permission_confirmed=True,
        max_bytes=1024,
    )
    assert oversized["supported"] is False
    assert oversized["warnings"]


def test_ingest_routes_auth_preflight_subtitle_and_media_upload(tmp_path: Path) -> None:
    client, _db, blobs = _build_test_app(tmp_path)

    # Sem autenticação -> 401
    unauth = client.post(
        "/v1/sources/preflight",
        json={"kind": "file", "filename": "a.srt", "permission_confirmed": True},
    )
    assert unauth.status_code == 401

    # Preflight autenticado
    pf = client.post(
        "/v1/sources/preflight",
        headers=_auth_headers(),
        json={"kind": "url", "url": "http://example.com/v.mp4", "permission_confirmed": True},
    )
    assert pf.status_code == 200
    assert pf.json()["supported"] is False
    assert "upload_file" in pf.json()["alternatives"]

    # Upload SRT -> transcrição imediata sem ASR
    srt_bytes = (FIXTURES_DIR / "sample_pt.srt").read_bytes()
    resp_srt = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("sample_pt.srt", srt_bytes, "application/x-subrip")},
        data={"title": "Fixture PT SRT", "language": "pt", "permission_confirmed": "true"},
    )
    assert resp_srt.status_code == 201
    srt_body = resp_srt.json()
    assert srt_body["asr_required"] is False
    assert srt_body["asr_skipped"] is True
    assert srt_body["segment_count"] == 3
    transcript_id = srt_body["transcript_id"]
    source_id = srt_body["source_id"]

    # Listagem de transcrições
    tr_list = client.get(f"/v1/sources/{source_id}/transcripts", headers=_auth_headers())
    assert tr_list.status_code == 200
    assert len(tr_list.json()["items"]) == 1
    assert tr_list.json()["items"][0]["id"] == transcript_id

    # Paginação e filtros de segmentos
    seg_page_1 = client.get(
        f"/v1/transcripts/{transcript_id}/segments",
        headers=_auth_headers(),
        params={"limit": 2},
    )
    assert seg_page_1.status_code == 200
    page1_data = seg_page_1.json()
    assert len(page1_data["items"]) == 2
    assert page1_data["next_cursor"] == "1"

    seg_page_2 = client.get(
        f"/v1/transcripts/{transcript_id}/segments",
        headers=_auth_headers(),
        params={"limit": 2, "cursor": page1_data["next_cursor"]},
    )
    assert seg_page_2.status_code == 200
    assert len(seg_page_2.json()["items"]) == 1
    assert seg_page_2.json()["next_cursor"] is None

    seg_filtered = client.get(
        f"/v1/transcripts/{transcript_id}/segments",
        headers=_auth_headers(),
        params={"from_ms": 15000, "to_ms": 25000, "q": "pausa"},
    )
    assert seg_filtered.status_code == 200
    assert len(seg_filtered.json()["items"]) == 1
    assert seg_filtered.json()["items"][0]["start_ms"] == 15450

    # Upload VTT -> transcrição imediata sem ASR
    vtt_bytes = (FIXTURES_DIR / "sample_en.vtt").read_bytes()
    resp_vtt = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("sample_en.vtt", vtt_bytes, "text/vtt")},
        data={"title": "Fixture EN VTT", "language": "en", "permission_confirmed": "true"},
    )
    assert resp_vtt.status_code == 201
    assert resp_vtt.json()["asr_required"] is False
    assert resp_vtt.json()["segment_count"] == 3

    # Upload MP3 real -> cria fonte + blob deduplicável
    mp3_bytes = (FIXTURES_DIR / "pt_tecnica.mp3").read_bytes()
    resp_mp3 = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("pt_tecnica.mp3", mp3_bytes, "audio/mpeg")},
        data={"title": "Áudio Técnico PT", "language": "pt", "permission_confirmed": "true"},
    )
    assert resp_mp3.status_code == 201
    mp3_body = resp_mp3.json()
    assert mp3_body["asr_required"] is True
    assert mp3_body["bytes"] == len(mp3_bytes)
    rel_sha = mp3_body["sha256"]
    assert (blobs.root_dir / rel_sha[:2] / rel_sha[2:4] / f"{rel_sha}.mp3").exists()

    # Upload duplicado por SHA-256 -> 409 com existing_source_id
    dup_resp = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("copia_tecnica.mp3", mp3_bytes, "audio/mpeg")},
        data={"title": "Cópia Duplicada", "language": "pt", "permission_confirmed": "true"},
    )
    assert dup_resp.status_code == 409
    assert dup_resp.json()["existing_source_id"] == mp3_body["source_id"]


def test_upload_rejections_permission_exe_fake_mp3_and_size_limit(tmp_path: Path) -> None:
    client, _db, _blobs = _build_test_app(tmp_path, max_upload_bytes=100)

    # Upload sem campo permission_confirmed (default False - M9) -> 422
    omitted_perm = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("ok.srt", b"1\n00:00:00,000 --> 00:00:01,000\nOi\n", "text/plain")},
        data={"title": "Sem campo permissão"},
    )
    assert omitted_perm.status_code == 422

    # Sem permission_confirmed -> 422
    no_perm = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("ok.srt", b"1\n00:00:00,000 --> 00:00:01,000\nOi\n", "text/plain")},
        data={"title": "Sem permissão", "permission_confirmed": "false"},
    )
    assert no_perm.status_code == 422

    # Extensão proibida (.exe) -> 422
    exe_resp = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("malware.exe", b"MZ\x90\x00", "application/octet-stream")},
        data={"title": "Binário", "permission_confirmed": "true"},
    )
    assert exe_resp.status_code == 422

    # Magic bytes falsos num .mp3 contendo HTML/script -> 422
    fake_mp3 = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("fake.mp3", b"<html><script>alert(1)</script></html>", "audio/mpeg")},
        data={"title": "Fake MP3", "permission_confirmed": "true"},
    )
    assert fake_mp3.status_code == 422

    # Acima de max_upload_bytes -> 413
    too_big = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("big.mp3", b"ID3" + b"\x00" * 150, "audio/mpeg")},
        data={"title": "Muito grande", "permission_confirmed": "true"},
    )
    assert too_big.status_code == 413
    assert too_big.json()["error"]["code"] == ErrorCode.PAYLOAD_TOO_LARGE


@pytest.mark.anyio
async def test_stream_upload_to_tempfile_streams_and_cleans_up_m8(tmp_path: Path) -> None:
    import hashlib

    payload = b"ID3" + b"x" * 2048

    class _FakeUpload:
        def __init__(self, data: bytes) -> None:
            self._data = data
            self._pos = 0

        async def read(self, size: int = -1) -> bytes:
            if self._pos >= len(self._data):
                return b""
            chunk = self._data[self._pos : self._pos + size]
            self._pos += len(chunk)
            return chunk

    tmp_file, sha256, total, head = await stream_upload_to_tempfile(
        _FakeUpload(payload), max_bytes=4096, chunk_size=256, head_bytes=64, temp_dir=tmp_path
    )
    try:
        assert tmp_file.exists()
        assert total == len(payload)
        assert sha256 == hashlib.sha256(payload).hexdigest()
        assert head == payload[:64]
    finally:
        tmp_file.unlink(missing_ok=True)

    with pytest.raises(DestiladorError) as exc_info:
        await stream_upload_to_tempfile(
            _FakeUpload(payload), max_bytes=512, chunk_size=256, temp_dir=tmp_path
        )
    assert exc_info.value.status_code == 413
    assert list(tmp_path.iterdir()) == []
