"""Adaptador nativo somente-legendas públicas para vídeos do YouTube (§3, DECISOES.md).

Nunca baixa mídia (áudio/vídeo) e nunca contorna DRM, paywalls ou login.
Todas as requisições HTTP externas passam pela proteção anti-SSRF.
"""

from __future__ import annotations

import html
import json
import re
import xml.etree.ElementTree as ET
from collections.abc import Callable
from dataclasses import dataclass
from urllib.parse import parse_qs, urlsplit

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.subtitles import SubtitleSegment, parse_subtitles
from packages.providers.url_rss import (
    ResolverFn,
    safe_fetch_with_redirects,
    validate_safe_public_url,
)

YOUTUBE_ALLOWED_HOSTS: frozenset[str] = frozenset(
    {
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtu.be",
        "www.youtu.be",
    }
)

DEFAULT_YOUTUBE_PREFERRED_LANGUAGES: tuple[str, ...] = ("pt", "pt-BR", "en")
MAX_YOUTUBE_PAGE_BYTES = 4 * 1024 * 1024
MAX_YOUTUBE_CAPTION_BYTES = 4 * 1024 * 1024
DEFAULT_YOUTUBE_TIMEOUT_S = 15.0

_VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")
_PLAYER_RESPONSE_MARKERS: tuple[str, ...] = (
    "var ytInitialPlayerResponse =",
    'window["ytInitialPlayerResponse"] =',
    "ytInitialPlayerResponse =",
)
_WHITESPACE_RE = re.compile(r"\s+")

YouTubeFetcherFn = Callable[[str, int], tuple[str, bytes, dict[str, str]]]

YOUTUBE_NO_CAPTIONS_MESSAGE = (
    "Este vídeo do YouTube não possui legendas públicas disponíveis. "
    "Use alternativas permitidas: envio de arquivo local (upload_file) "
    "ou legenda SRT/VTT (upload_subtitle)."
)
YOUTUBE_RESTRICTED_MESSAGE = (
    "Este vídeo do YouTube é privado, restrito por idade, protegido por DRM "
    "ou exige autenticação e não pode ser importado. "
    "Use envio de arquivo local (upload_file) ou legenda SRT/VTT (upload_subtitle)."
)


@dataclass(frozen=True)
class YouTubeCaptionResult:
    """Resultado normalizado da extração de legendas públicas do YouTube."""

    video_id: str
    canonical_url: str
    title: str
    language: str
    method: str  # "human_caption" | "auto_caption"
    segments: list[SubtitleSegment]
    snapshot_bytes: bytes


def is_youtube_host(hostname: str) -> bool:
    """Retorna True se o host pertence à allowlist oficial do YouTube."""
    cleaned = hostname.strip().lower().rstrip(".")
    return cleaned in YOUTUBE_ALLOWED_HOSTS


def extract_youtube_video_id(url: str) -> str | None:
    """Extrai o identificador de 11 caracteres de URLs watch, youtu.be, shorts, live ou embed."""
    parsed = urlsplit(url.strip())
    host = (parsed.hostname or "").lower().rstrip(".")
    if not is_youtube_host(host):
        return None

    candidate: str | None = None
    path_parts = [part for part in parsed.path.split("/") if part]

    if host in ("youtu.be", "www.youtu.be"):
        if path_parts:
            candidate = path_parts[0]
    else:
        if not path_parts:
            return None
        first = path_parts[0].lower()
        if first == "watch":
            qs = parse_qs(parsed.query)
            v_values = qs.get("v")
            if v_values:
                candidate = v_values[0].strip()
        elif first in ("shorts", "live", "embed", "v") and len(path_parts) >= 2:
            candidate = path_parts[1].strip()

    if candidate and _VIDEO_ID_RE.match(candidate):
        return candidate
    return None


def normalize_youtube_url(
    url: str,
    *,
    resolver: ResolverFn | None = None,
) -> tuple[str, str]:
    """Valida SSRF, verifica host do YouTube e retorna `(canonical_watch_url, video_id)`."""
    safe_url = validate_safe_public_url(url, resolver=resolver)
    video_id = extract_youtube_video_id(safe_url)
    if video_id is None:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            "Link do YouTube inválido ou sem identificador de vídeo suportado "
            "(use links watch, youtu.be, shorts ou live). "
            "Alternativas: upload_file ou upload_subtitle.",
            status_code=422,
        )
    return f"https://www.youtube.com/watch?v={video_id}", video_id


def _extract_balanced_json(text: str, start_idx: int) -> str | None:
    """Extrai um objeto JSON `{...}` balanceado a partir de `start_idx`."""
    brace_start = text.find("{", start_idx)
    if brace_start < 0:
        return None
    depth = 0
    in_string = False
    escaped = False
    for idx in range(brace_start, len(text)):
        ch = text[idx]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[brace_start : idx + 1]
    return None


def extract_player_response(html_text: str) -> dict[str, object]:
    """Extrai o objeto JSON `ytInitialPlayerResponse` de uma página watch do YouTube."""
    for marker in _PLAYER_RESPONSE_MARKERS:
        pos = html_text.find(marker)
        if pos < 0:
            continue
        raw_json = _extract_balanced_json(html_text, pos + len(marker))
        if not raw_json:
            continue
        try:
            parsed = json.loads(raw_json)
        except json.JSONDecodeError:
            continue
        if isinstance(parsed, dict):
            return parsed
    raise DestiladorError(
        ErrorCode.SOURCE_UNSUPPORTED,
        YOUTUBE_NO_CAPTIONS_MESSAGE,
        status_code=422,
    )


def _normalize_lang(code: str) -> str:
    return code.strip().lower().replace("_", "-")


def _base_lang(code: str) -> str:
    norm = _normalize_lang(code)
    return norm.split("-", 1)[0] if "-" in norm else norm


def select_caption_track(
    tracks: list[dict[str, object]],
    preferred_languages: list[str] | tuple[str, ...] | None = None,
) -> tuple[dict[str, object], str]:
    """Seleciona trilha priorizando `human_caption` sobre `auto_caption` e idiomas preferidos."""
    valid_tracks = [
        track
        for track in tracks
        if isinstance(track, dict)
        and isinstance(track.get("baseUrl"), str)
        and str(track["baseUrl"]).strip()
    ]
    if not valid_tracks:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_NO_CAPTIONS_MESSAGE,
            status_code=422,
        )

    prefs = [
        _normalize_lang(lang)
        for lang in (preferred_languages or DEFAULT_YOUTUBE_PREFERRED_LANGUAGES)
        if isinstance(lang, str) and lang.strip()
    ]
    if not prefs:
        prefs = [_normalize_lang(lang) for lang in DEFAULT_YOUTUBE_PREFERRED_LANGUAGES]

    human_tracks = [t for t in valid_tracks if str(t.get("kind") or "").lower() != "asr"]
    auto_tracks = [t for t in valid_tracks if str(t.get("kind") or "").lower() == "asr"]

    for tier_tracks, method in ((human_tracks, "human_caption"), (auto_tracks, "auto_caption")):
        if not tier_tracks:
            continue
        for pref in prefs:
            pref_base = _base_lang(pref)
            # 1) Match exato (ex.: pt-br == pt-br)
            for track in tier_tracks:
                lang = _normalize_lang(str(track.get("languageCode") or ""))
                if lang == pref:
                    return track, method
            # 2) Match pelo idioma base (ex.: pt -> pt-BR ou pt-BR -> pt)
            for track in tier_tracks:
                lang = _normalize_lang(str(track.get("languageCode") or ""))
                if lang and _base_lang(lang) == pref_base:
                    return track, method
        # 3) Fallback para primeira trilha disponível deste nível (humana antes de automática)
        return tier_tracks[0], method

    raise DestiladorError(
        ErrorCode.SOURCE_UNSUPPORTED,
        YOUTUBE_NO_CAPTIONS_MESSAGE,
        status_code=422,
    )


def _clean_caption_text(raw_text: str) -> str:
    unescaped = html.unescape(raw_text)
    cleaned = _WHITESPACE_RE.sub(" ", unescaped).strip()
    return cleaned


def parse_youtube_caption_payload(raw_bytes: bytes) -> list[SubtitleSegment]:
    """Faz parse de legendas do YouTube (XML timedtext, format=3 ou WebVTT)."""
    text = raw_bytes.decode("utf-8", errors="replace").strip()
    if not text:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_NO_CAPTIONS_MESSAGE,
            status_code=422,
        )

    if text.startswith("WEBVTT"):
        return parse_subtitles(text, ".vtt")

    try:
        root = ET.fromstring(text)
    except ET.ParseError as exc:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_NO_CAPTIONS_MESSAGE,
            status_code=422,
        ) from exc

    raw_items: list[tuple[int, int, str]] = []
    # Formato clássico: <transcript><text start="1.2" dur="3.4">...</text></transcript>
    for elem in root.iter():
        tag = elem.tag.split("}", 1)[-1].lower()
        if tag == "text":
            raw_content = "".join(elem.itertext())
            cleaned = _clean_caption_text(raw_content)
            if not cleaned:
                continue
            try:
                start_ms = max(0, int(round(float(elem.attrib.get("start", "0")) * 1000)))
            except ValueError:
                start_ms = 0
            try:
                dur_ms = int(round(float(elem.attrib.get("dur", "2.0")) * 1000))
            except ValueError:
                dur_ms = 2000
            end_ms = max(start_ms + 1, start_ms + max(1, dur_ms))
            raw_items.append((start_ms, end_ms, cleaned))
        elif tag == "p":
            # Formato timedtext v3: <p t="1200" d="3400"><s>...</s></p>
            raw_content = "".join(elem.itertext())
            cleaned = _clean_caption_text(raw_content)
            if not cleaned:
                continue
            try:
                start_ms = max(0, int(elem.attrib.get("t", "0")))
            except ValueError:
                start_ms = 0
            try:
                dur_ms = int(elem.attrib.get("d", "2000"))
            except ValueError:
                dur_ms = 2000
            end_ms = max(start_ms + 1, start_ms + max(1, dur_ms))
            raw_items.append((start_ms, end_ms, cleaned))

    if not raw_items:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_NO_CAPTIONS_MESSAGE,
            status_code=422,
        )

    segments: list[SubtitleSegment] = []
    for ordinal, (start_ms, end_ms, seg_text) in enumerate(raw_items):
        segments.append(
            SubtitleSegment(
                ordinal=ordinal,
                start_ms=start_ms,
                end_ms=max(start_ms + 1, end_ms),
                text=seg_text,
            )
        )
    return segments


def _check_playability(player_response: dict[str, object]) -> None:
    playability = player_response.get("playabilityStatus")
    if not isinstance(playability, dict):
        return
    status = str(playability.get("status") or "").strip().upper()
    reason = str(playability.get("reason") or "").strip().lower()
    if status in {
        "LOGIN_REQUIRED",
        "UNPLAYABLE",
        "ERROR",
        "AGE_CHECK_REQUIRED",
        "CONTENT_CHECK_REQUIRED",
    }:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_RESTRICTED_MESSAGE,
            status_code=422,
        )
    if any(
        word in reason for word in ("private", "sign in", "age", "drm", "members-only", "paywall")
    ):
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            YOUTUBE_RESTRICTED_MESSAGE,
            status_code=422,
        )


def fetch_youtube_captions(
    url: str,
    *,
    preferred_languages: list[str] | tuple[str, ...] | None = None,
    resolver: ResolverFn | None = None,
    fetcher: YouTubeFetcherFn | None = None,
    timeout_s: float = DEFAULT_YOUTUBE_TIMEOUT_S,
) -> YouTubeCaptionResult:
    """Busca legendas públicas de um vídeo do YouTube via HTTP anti-SSRF sem baixar mídia."""
    canonical_url, video_id = normalize_youtube_url(url, resolver=resolver)

    def _do_fetch(target_url: str, max_bytes: int) -> tuple[str, bytes, dict[str, str]]:
        if fetcher is not None:
            return fetcher(target_url, max_bytes)
        return safe_fetch_with_redirects(
            target_url,
            max_bytes=max_bytes,
            timeout_s=timeout_s,
            resolver=resolver,
        )

    _, page_bytes, _ = _do_fetch(canonical_url, MAX_YOUTUBE_PAGE_BYTES)
    html_text = page_bytes.decode("utf-8", errors="replace")
    player_response = extract_player_response(html_text)
    _check_playability(player_response)

    video_details = player_response.get("videoDetails")
    title = ""
    if isinstance(video_details, dict):
        title = str(video_details.get("title") or "").strip()
    if not title:
        title = f"YouTube {video_id}"

    captions_obj = player_response.get("captions")
    tracks: list[dict[str, object]] = []
    if isinstance(captions_obj, dict):
        renderer = captions_obj.get("playerCaptionsTracklistRenderer")
        if isinstance(renderer, dict):
            raw_tracks = renderer.get("captionTracks")
            if isinstance(raw_tracks, list):
                tracks = [t for t in raw_tracks if isinstance(t, dict)]

    chosen_track, method = select_caption_track(tracks, preferred_languages=preferred_languages)
    caption_url = str(chosen_track["baseUrl"]).strip()
    # Valida proteção anti-SSRF também na URL da legenda
    validate_safe_public_url(caption_url, resolver=resolver)

    _, caption_bytes, _ = _do_fetch(caption_url, MAX_YOUTUBE_CAPTION_BYTES)
    segments = parse_youtube_caption_payload(caption_bytes)
    track_lang = str(chosen_track.get("languageCode") or "").strip() or "pt"

    snapshot_lines = [title, canonical_url, ""]
    snapshot_lines.extend(seg.text for seg in segments)
    snapshot_bytes = ("\n".join(snapshot_lines) + "\n").encode("utf-8")

    return YouTubeCaptionResult(
        video_id=video_id,
        canonical_url=canonical_url,
        title=title,
        language=track_lang,
        method=method,
        segments=segments,
        snapshot_bytes=snapshot_bytes,
    )
