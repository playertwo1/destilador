"""Testes unitários do adaptador nativo de legendas públicas do YouTube."""

from __future__ import annotations

import json
from typing import Any

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.url_rss import SupportedUrlAdapter
from packages.providers.youtube_captions import (
    YoutubeCaptionTrack,
    extract_youtube_video_id,
    fetch_youtube_captions,
    normalize_youtube_url,
    parse_caption_payload,
    select_caption_track,
    youtube_transcript_to_snapshot_bytes,
)

_PUBLIC_RESOLVER = lambda _host: ["93.184.216.34"]  # noqa: E731
_PRIVATE_RESOLVER = lambda _host: ["127.0.0.1"]  # noqa: E731


def _watch_html(player_response: dict[str, Any]) -> bytes:
    payload = json.dumps(player_response, ensure_ascii=False)
    return (
        "<!doctype html><html><head><title>YouTube</title></head><body>"
        f"<script>var ytInitialPlayerResponse = {payload};</script>"
        "</body></html>"
    ).encode()


@pytest.mark.parametrize(
    ("raw_url", "expected_id"),
    [
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
        ("https://youtube.com/watch?v=dQw4w9WgXcQ&t=42s&utm_source=test", "dQw4w9WgXcQ"),
        ("https://m.youtube.com/watch?v=AbCdEfGhIjK&feature=share", "AbCdEfGhIjK"),
        ("https://music.youtube.com/watch?v=1234567890_", "1234567890_"),
        ("https://youtu.be/dQw4w9WgXcQ?si=abc123&t=15", "dQw4w9WgXcQ"),
        ("https://www.youtube.com/shorts/AbCdEfGhIjK?feature=share", "AbCdEfGhIjK"),
        ("https://www.youtube.com/live/ZyXwVuTsRqP?si=xyz", "ZyXwVuTsRqP"),
        ("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ],
)
def test_youtube_url_normalization_and_video_id_extraction(
    raw_url: str,
    expected_id: str,
) -> None:
    canonical, video_id = normalize_youtube_url(raw_url)
    assert video_id == expected_id
    assert canonical == f"https://www.youtube.com/watch?v={expected_id}"
    assert extract_youtube_video_id(raw_url) == expected_id

    adapter = SupportedUrlAdapter(resolver=_PUBLIC_RESOLVER)
    assert adapter.classify_and_validate(raw_url, kind="youtube") == canonical


@pytest.mark.parametrize(
    "invalid_url",
    [
        "https://www.youtube.com/playlist?list=PL1234567890",
        "https://www.youtube.com/@channelname",
        "https://www.youtube.com/channel/UC1234567890",
        "https://www.youtube.com/",
        "https://www.youtube.com/watch?v=too_short",
        "https://youtu.be/",
        "https://example.com/watch?v=dQw4w9WgXcQ",
        "https://evil-youtube.com/watch?v=dQw4w9WgXcQ",
    ],
)
def test_youtube_invalid_urls_rejected_with_fallback_alternatives(invalid_url: str) -> None:
    adapter = SupportedUrlAdapter(resolver=_PUBLIC_RESOLVER)
    with pytest.raises(DestiladorError) as exc_info:
        adapter.classify_and_validate(invalid_url, kind="youtube")
    err = exc_info.value
    assert err.code == ErrorCode.SOURCE_UNSUPPORTED
    assert err.status_code == 422
    assert err.alternatives == ["upload_file", "upload_subtitle"]
    assert "upload_file" not in err.message
    assert "upload_subtitle" not in err.message


def test_supported_url_adapter_still_rejects_youtube_under_kind_url() -> None:
    adapter = SupportedUrlAdapter(resolver=_PUBLIC_RESOLVER)
    with pytest.raises(DestiladorError) as exc_info:
        adapter.classify_and_validate("https://www.youtube.com/watch?v=dQw4w9WgXcQ", kind="url")
    assert exc_info.value.code == ErrorCode.SOURCE_UNSUPPORTED
    assert exc_info.value.status_code == 422


def test_youtube_adapter_blocks_ssrf_hosts_schemes_and_redirects() -> None:
    adapter_private = SupportedUrlAdapter(resolver=_PRIVATE_RESOLVER)
    with pytest.raises(DestiladorError) as exc_dns:
        adapter_private.classify_and_validate(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            kind="youtube",
        )
    assert exc_dns.value.code == ErrorCode.FORBIDDEN
    assert exc_dns.value.status_code == 403

    adapter_public = SupportedUrlAdapter(resolver=_PUBLIC_RESOLVER)
    with pytest.raises(DestiladorError) as exc_http:
        adapter_public.classify_and_validate(
            "http://www.youtube.com/watch?v=dQw4w9WgXcQ",
            kind="youtube",
        )
    assert exc_http.value.code == ErrorCode.FORBIDDEN

    with pytest.raises(DestiladorError) as exc_ip:
        adapter_public.classify_and_validate(
            "https://169.254.169.254/watch?v=dQw4w9WgXcQ",
            kind="youtube",
        )
    assert exc_ip.value.code == ErrorCode.FORBIDDEN

    def _redirect_to_loopback(
        url: str, timeout_s: float, max_bytes: int
    ) -> tuple[int, dict[str, str], bytes]:
        _ = (url, timeout_s, max_bytes)
        return 302, {"location": "https://127.0.0.1/internal"}, b""

    with pytest.raises(DestiladorError) as exc_redir:
        fetch_youtube_captions(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            fetcher=_redirect_to_loopback,
            resolver=_PUBLIC_RESOLVER,
        )
    assert exc_redir.value.code == ErrorCode.FORBIDDEN


@pytest.mark.parametrize(
    "caption_url",
    [
        "https://example.com/api/timedtext?v=dQw4w9WgXcQ",
        "https://www.youtube.com.example.com/api/timedtext",
        "https://www.youtube.com@example.com/api/timedtext",
        "//example.com/api/timedtext",
    ],
)
def test_fetch_youtube_captions_rejects_caption_url_outside_youtube(caption_url: str) -> None:
    fetched: list[str] = []
    html_body = _watch_html(
        {
            "playabilityStatus": {"status": "OK"},
            "captions": {
                "playerCaptionsTracklistRenderer": {
                    "captionTracks": [{"baseUrl": caption_url, "languageCode": "pt"}]
                }
            },
        }
    )

    def _fetcher(url: str, timeout_s: float, max_bytes: int) -> tuple[int, dict[str, str], bytes]:
        _ = (timeout_s, max_bytes)
        fetched.append(url)
        return 200, {"content-type": "text/html"}, html_body

    with pytest.raises(DestiladorError) as exc:
        fetch_youtube_captions(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            fetcher=_fetcher,
            resolver=_PUBLIC_RESOLVER,
        )
    assert exc.value.code == ErrorCode.FORBIDDEN
    assert fetched == ["https://www.youtube.com/watch?v=dQw4w9WgXcQ"]


@pytest.mark.parametrize("redirect_step", ["watch", "caption"])
def test_fetch_youtube_captions_rejects_redirect_outside_youtube(redirect_step: str) -> None:
    fetched: list[str] = []
    html_body = _watch_html(
        {
            "playabilityStatus": {"status": "OK"},
            "captions": {
                "playerCaptionsTracklistRenderer": {
                    "captionTracks": [
                        {
                            "baseUrl": "https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ",
                            "languageCode": "pt",
                        }
                    ]
                }
            },
        }
    )

    def _fetcher(url: str, timeout_s: float, max_bytes: int) -> tuple[int, dict[str, str], bytes]:
        _ = (timeout_s, max_bytes)
        fetched.append(url)
        is_caption = "/api/timedtext" in url
        if is_caption == (redirect_step == "caption"):
            return 302, {"location": "https://example.com/other"}, b""
        return 200, {"content-type": "text/html"}, html_body

    with pytest.raises(DestiladorError) as exc:
        fetch_youtube_captions(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            fetcher=_fetcher,
            resolver=_PUBLIC_RESOLVER,
        )
    assert exc.value.code == ErrorCode.FORBIDDEN
    assert not any("example.com" in url for url in fetched)


def test_select_caption_track_prefers_human_before_auto_and_respects_language_order() -> None:
    tracks = [
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=en&kind=asr",
            language_code="en",
            method="auto_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=es",
            language_code="es",
            method="human_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=en",
            language_code="en",
            method="human_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=pt&kind=asr",
            language_code="pt",
            method="auto_caption",
        ),
    ]

    # Preferência pt-BR -> en: escolhe human_caption em en antes de auto_caption em pt
    selected_en = select_caption_track(tracks, preferred_languages=["pt-BR", "en", "es"])
    assert selected_en.method == "human_caption"
    assert selected_en.language_code == "en"

    # Preferência es -> en: respeita ordem es antes de en
    selected_es = select_caption_track(tracks, preferred_languages=["es", "en"])
    assert selected_es.method == "human_caption"
    assert selected_es.language_code == "es"

    # Quando só há auto_caption nos idiomas preferidos (human em ja não está na lista)
    auto_only_for_pref = [
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=ja",
            language_code="ja",
            method="human_caption",
        ),
        YoutubeCaptionTrack(
            base_url="https://www.youtube.com/api/timedtext?v=abc&lang=pt-BR&kind=asr",
            language_code="pt-BR",
            method="auto_caption",
        ),
    ]
    selected_auto = select_caption_track(auto_only_for_pref, preferred_languages=["pt", "en"])
    assert selected_auto.method == "auto_caption"
    assert selected_auto.language_code == "pt-BR"


def test_parse_caption_payload_supports_xml_timedtext_json3_vtt_and_blocks_xxe() -> None:
    xml_srv1 = (
        b'<?xml version="1.0" encoding="utf-8"?>'
        b"<transcript>"
        b'<text start="0.5" dur="2.5">Ol&#225; &amp; bem-vindos</text>'
        b'<text start="3.0" dur="3.2">Segunda frase da aula.</text>'
        b"</transcript>"
    )
    segs_xml = parse_caption_payload(xml_srv1, "text/xml")
    assert len(segs_xml) == 2
    assert segs_xml[0].start_ms == 500
    assert segs_xml[0].end_ms == 3000
    assert segs_xml[0].text == "Olá & bem-vindos"

    xml_srv3 = (
        b'<timedtext format="3"><body>'
        b'<p t="1000" d="1500"><s>Primeiro</s> <s>bloco</s></p>'
        b'<p t="2600" d="0">Sem duracao explicita</p>'
        b"</body></timedtext>"
    )
    segs_srv3 = parse_caption_payload(xml_srv3, "application/xml")
    assert len(segs_srv3) == 2
    assert segs_srv3[0].text == "Primeiro bloco"
    assert segs_srv3[1].end_ms > segs_srv3[1].start_ms

    json3_body = json.dumps(
        {
            "events": [
                {
                    "tStartMs": 0,
                    "dDurationMs": 2000,
                    "segs": [{"utf8": "Intro "}, {"utf8": "JSON3"}],
                },
                {"tStartMs": 2100, "dDurationMs": 1000, "segs": [{"utf8": "\n"}]},
                {"tStartMs": 2500, "dDurationMs": 1800, "segs": [{"utf8": "Conclusão"}]},
            ]
        }
    ).encode("utf-8")
    segs_json3 = parse_caption_payload(json3_body, "application/json")
    assert [s.text for s in segs_json3] == ["Intro JSON3", "Conclusão"]
    assert segs_json3[0].ordinal == 0
    assert segs_json3[1].ordinal == 1

    vtt_body = b"WEBVTT\n\n00:00:01.000 --> 00:00:03.500\nLegenda WebVTT\n"
    segs_vtt = parse_caption_payload(vtt_body, "text/vtt")
    assert len(segs_vtt) == 1
    assert segs_vtt[0].text == "Legenda WebVTT"

    xxe_xml = (
        b'<!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>'
        b'<transcript><text start="0" dur="1">&xxe;</text></transcript>'
    )
    with pytest.raises(DestiladorError) as exc_xxe:
        parse_caption_payload(xxe_xml, "text/xml")
    assert exc_xxe.value.code == ErrorCode.VALIDATION_ERROR


@pytest.mark.parametrize(
    "player_response",
    [
        {
            "playabilityStatus": {
                "status": "LOGIN_REQUIRED",
                "reason": "Sign in to confirm your age",
            }
        },
        {"playabilityStatus": {"status": "UNPLAYABLE", "reason": "This video is private"}},
        {"playabilityStatus": {"status": "OK"}, "streamingData": {"drmFamilies": ["WIDEVINE"]}},
        {
            "playabilityStatus": {"status": "OK"},
            "captions": {"playerCaptionsTracklistRenderer": {"captionTracks": []}},
        },
    ],
)
def test_fetch_youtube_captions_rejects_restricted_or_captionless_videos(
    player_response: dict[str, Any],
) -> None:
    html_bytes = _watch_html(player_response)

    def _fetcher(url: str, timeout_s: float, max_bytes: int) -> tuple[int, dict[str, str], bytes]:
        _ = (url, timeout_s, max_bytes)
        return 200, {"content-type": "text/html; charset=utf-8"}, html_bytes

    with pytest.raises(DestiladorError) as exc_info:
        fetch_youtube_captions(
            "https://youtu.be/dQw4w9WgXcQ",
            fetcher=_fetcher,
            resolver=_PUBLIC_RESOLVER,
        )
    err = exc_info.value
    assert err.code == ErrorCode.SOURCE_UNSUPPORTED
    assert err.status_code == 422
    assert err.alternatives == ["upload_file", "upload_subtitle"]
    assert "Traceback" not in err.message
    assert "upload_file" not in err.message
    assert "upload_subtitle" not in err.message


def test_fetch_youtube_captions_success_and_snapshot_bytes() -> None:
    player_response = {
        "playabilityStatus": {"status": "OK"},
        "videoDetails": {"title": "Aula de Sistemas Distribuídos"},
        "captions": {
            "playerCaptionsTracklistRenderer": {
                "captionTracks": [
                    {
                        "baseUrl": "https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ&lang=pt-BR",
                        "languageCode": "pt-BR",
                        "vssId": ".pt-BR",
                        "name": {"simpleText": "Português (Brasil)"},
                    },
                    {
                        "baseUrl": "https://www.youtube.com/api/timedtext?v=dQw4w9WgXcQ&lang=pt&kind=asr",
                        "languageCode": "pt",
                        "kind": "asr",
                        "vssId": "a.pt",
                    },
                ]
            }
        },
    }
    html_bytes = _watch_html(player_response)
    caption_xml = (
        "<transcript>"
        '<text start="0.0" dur="3.5">Consenso distribuído exige tolerância a falhas.</text>'
        '<text start="3.5" dur="4.0">Raft separa eleição de líder e replicação de log.</text>'
        "</transcript>"
    ).encode()

    def _fetcher(url: str, timeout_s: float, max_bytes: int) -> tuple[int, dict[str, str], bytes]:
        _ = (timeout_s, max_bytes)
        if "/api/timedtext" in url:
            return 200, {"content-type": "text/xml; charset=utf-8"}, caption_xml
        return 200, {"content-type": "text/html; charset=utf-8"}, html_bytes

    extracted = fetch_youtube_captions(
        "https://youtu.be/dQw4w9WgXcQ?t=12",
        preferred_languages=["pt-BR", "en"],
        fetcher=_fetcher,
        resolver=_PUBLIC_RESOLVER,
    )
    assert extracted.video_id == "dQw4w9WgXcQ"
    assert extracted.canonical_url == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    assert extracted.title == "Aula de Sistemas Distribuídos"
    assert extracted.language == "pt-BR"
    assert extracted.method == "human_caption"
    assert len(extracted.segments) == 2

    snapshot = youtube_transcript_to_snapshot_bytes(extracted).decode("utf-8")
    assert snapshot.startswith("# Aula de Sistemas Distribuídos\n\n")
    assert "Consenso distribuído" in snapshot
