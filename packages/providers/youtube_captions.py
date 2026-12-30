"""Adaptador nativo somente de legendas públicas do YouTube (anti-SSRF, sem download de mídia)."""

from __future__ import annotations

import html
import json
import re
import xml.etree.ElementTree as ET
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any
from urllib.parse import parse_qs, urljoin, urlsplit

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.subtitles import SubtitleSegment, parse_vtt
from packages.providers.url_rss import (
    FetcherFn,
    ResolverFn,
    safe_fetch_with_redirects,
    validate_safe_public_url,
)

MAX_YOUTUBE_WATCH_HTML_BYTES = 5 * 1024 * 1024
MAX_YOUTUBE_CAPTION_BYTES = 5 * 1024 * 1024
DEFAULT_YOUTUBE_PREFERRED_LANGUAGES: tuple[str, ...] = ("pt-BR", "pt", "en")
YOUTUBE_FALLBACK_ALTERNATIVES: tuple[str, ...] = ("upload_file", "upload_subtitle")
_FALLBACK_GUIDANCE = (
    "Como alternativa, envie um arquivo local autorizado (upload_file) "
    "ou importe uma legenda SRT/VTT (upload_subtitle)."
)

YOUTUBE_WATCH_HOSTS: frozenset[str] = frozenset(
    {
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtube-nocookie.com",
        "www.youtube-nocookie.com",
    }
)
YOUTUBE_SHORT_HOSTS: frozenset[str] = frozenset({"youtu.be", "www.youtu.be"})
YOUTUBE_ALLOWED_HOSTS: frozenset[str] = YOUTUBE_WATCH_HOSTS | YOUTUBE_SHORT_HOSTS

_VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")
_PLAYER_RESPONSE_MARKERS: tuple[re.Pattern[str], ...] = (
    re.compile(
        r"(?:var\s+|window\s*\[\s*['\"]ytInitialPlayerResponse['\"]\s*\]\s*=\s*"
        r"|ytInitialPlayerResponse\s*=\s*)"
    ),
)
_XML_TAG_RE = re.compile(r"<[^>]+>")
_MULTI_SPACE_RE = re.compile(r"\s+")
_XXE_PATTERN = re.compile(rb"<!\s*(?:doctype|entity)\b", re.IGNORECASE)
_XXE_TEXT_PATTERN = re.compile(r"<!\s*(?:doctype|entity)\b", re.IGNORECASE)

_BLOCKED_PLAYABILITY_STATUSES: frozenset[str] = frozenset(
    {
        "LOGIN_REQUIRED",
        "UNPLAYABLE",
        "ERROR",
        "CONTENT_CHECK_REQUIRED",
        "AGE_CHECK_REQUIRED",
        "LIVE_STREAM_OFFLINE",
    }
)
_RESTRICTED_REASON_HINTS: tuple[str, ...] = (
    "private",
    "privado",
    "sign in",
    "login",
    "age",
    "idade",
    "members-only",
    "membros",
    "drm",
    "purchase",
    "rent",
    "paid",
    "unavailable",
    "indisponível",
)


@dataclass(frozen=True, slots=True)
class YoutubeCaptionTrack:
    """Metadados normalizados de uma faixa pública de legenda do YouTube."""

    base_url: str
    language_code: str
    method: str  # "human_caption" | "auto_caption"
    name: str | None = None


@dataclass(frozen=True, slots=True)
class ExtractedYoutubeTranscript:
    """Transcrição extraída exclusivamente das legendas públicas do YouTube."""

    video_id: str
    canonical_url: str
    title: str | None
    language: str
    method: str  # "human_caption" | "auto_caption"
    segments: list[SubtitleSegment]
    cleaned_text: str


def _unsupported_youtube_error(message: str) -> DestiladorError:
    return DestiladorError(
        ErrorCode.SOURCE_UNSUPPORTED,
        message,
        status_code=422,
        retryable=False,
        alternatives=list(YOUTUBE_FALLBACK_ALTERNATIVES),
    )


def is_youtube_host(hostname: str) -> bool:
    """Retorna True se o hostname pertencer aos domínios públicos do YouTube."""
    cleaned = hostname.strip().lower().rstrip(".")
    return cleaned in YOUTUBE_ALLOWED_HOSTS


def extract_youtube_video_id(url: str) -> str:
    """Extrai e valida o ID de 11 caracteres de uma URL pública de vídeo do YouTube.

    Suporta:
    - `https://www.youtube.com/watch?v=<id>` (inclui `youtube.com`, `m.`, `music.`)
    - `https://youtu.be/<id>`
    - `https://www.youtube.com/shorts/<id>`
    - `https://www.youtube.com/live/<id>`
    - `https://www.youtube.com/embed/<id>` e `youtube-nocookie.com/embed/<id>`

    Rejeita playlists, canais, páginas iniciais, hosts externos e IDs malformados.
    """
    parsed = urlsplit(url.strip())
    hostname = (parsed.hostname or "").lower().rstrip(".")
    if not is_youtube_host(hostname):
        raise _unsupported_youtube_error(
            "URL não pertence a um domínio suportado do YouTube. "
            "Envie um arquivo local (upload_file) ou legenda SRT/VTT (upload_subtitle)."
        )

    path_parts = [part for part in parsed.path.split("/") if part]
    candidate_id: str | None = None

    if hostname in YOUTUBE_SHORT_HOSTS:
        if len(path_parts) == 1:
            candidate_id = path_parts[0]
    else:
        if path_parts and path_parts[0] == "watch":
            qs = parse_qs(parsed.query, keep_blank_values=False)
            v_values = qs.get("v")
            if v_values:
                candidate_id = v_values[0].strip()
        elif len(path_parts) >= 2 and path_parts[0] in ("shorts", "live", "embed"):
            candidate_id = path_parts[1].strip()
        elif path_parts and path_parts[0] == "playlist":
            raise _unsupported_youtube_error(
                "Playlists do YouTube não são suportadas; informe links individuais de vídeos, "
                "ou envie um arquivo local (upload_file) ou legenda SRT/VTT (upload_subtitle)."
            )

    if not candidate_id or not _VIDEO_ID_RE.match(candidate_id):
        raise _unsupported_youtube_error(
            "Link do YouTube inválido ou sem vídeo identificável. "
            "Use um link watch, youtu.be, shorts ou live, "
            "ou importe via upload_file/upload_subtitle."
        )

    return candidate_id


def normalize_youtube_url(url: str) -> tuple[str, str]:
    """Normaliza uma URL do YouTube para `(canonical_watch_url, video_id)`."""
    video_id = extract_youtube_video_id(url)
    canonical_url = f"https://www.youtube.com/watch?v={video_id}"
    return canonical_url, video_id


def _normalize_lang_code(code: str) -> str:
    return code.strip().replace("_", "-").lower()


def _base_lang(normalized_code: str) -> str:
    return normalized_code.split("-", 1)[0]


def _extract_track_name(raw_name: Any) -> str | None:
    if isinstance(raw_name, dict):
        simple = raw_name.get("simpleText")
        if isinstance(simple, str) and simple.strip():
            return simple.strip()
        runs = raw_name.get("runs")
        if isinstance(runs, list):
            parts = [str(r.get("text") or "") for r in runs if isinstance(r, dict)]
            joined = "".join(parts).strip()
            if joined:
                return joined
    elif isinstance(raw_name, str) and raw_name.strip():
        return raw_name.strip()
    return None


def extract_player_response(html_text: str) -> dict[str, Any]:
    """Extrai o objeto JSON `ytInitialPlayerResponse` embutido na página watch do YouTube."""
    decoder = json.JSONDecoder()
    for pattern in _PLAYER_RESPONSE_MARKERS:
        for match in pattern.finditer(html_text):
            pos = match.end()
            while pos < len(html_text) and html_text[pos].isspace():
                pos += 1
            if pos >= len(html_text) or html_text[pos] != "{":
                continue
            try:
                parsed, _ = decoder.raw_decode(html_text, pos)
            except json.JSONDecodeError:
                continue
            if isinstance(parsed, dict):
                return parsed

    raise _unsupported_youtube_error(
        "Não foi possível localizar metadados públicos de legendas neste vídeo do YouTube. "
        f"{_FALLBACK_GUIDANCE}"
    )


def validate_playability(player_response: dict[str, Any]) -> None:
    """Rejeita vídeos privados, com login obrigatório, restrição de idade, DRM ou indisponíveis."""
    playability = player_response.get("playabilityStatus")
    if not isinstance(playability, dict):
        return

    status = str(playability.get("status") or "").strip().upper()
    reason = str(playability.get("reason") or "").strip()
    reason_lower = reason.lower()

    if playability.get("desktopLegacyAgeGateReason"):
        raise _unsupported_youtube_error(
            "Vídeo do YouTube com restrição de idade não é suportado sem autenticação. "
            f"{_FALLBACK_GUIDANCE}"
        )

    if status and status != "OK":
        if status in _BLOCKED_PLAYABILITY_STATUSES or any(
            hint in reason_lower for hint in _RESTRICTED_REASON_HINTS
        ):
            raise _unsupported_youtube_error(
                "Vídeo do YouTube privado, restrito, protegido por DRM "
                f"ou indisponível para acesso público. {_FALLBACK_GUIDANCE}"
            )
        raise _unsupported_youtube_error(
            f"Vídeo do YouTube indisponível para leitura pública de legendas. {_FALLBACK_GUIDANCE}"
        )

    streaming = player_response.get("streamingData")
    if isinstance(streaming, dict) and streaming.get("drmFamilies"):
        raise _unsupported_youtube_error(
            f"Vídeo protegido por DRM não é suportado. {_FALLBACK_GUIDANCE}"
        )


def _extract_caption_tracks(player_response: dict[str, Any]) -> list[YoutubeCaptionTrack]:
    captions = player_response.get("captions")
    if not isinstance(captions, dict):
        return []
    renderer = captions.get("playerCaptionsTracklistRenderer")
    if not isinstance(renderer, dict):
        return []
    raw_tracks = renderer.get("captionTracks")
    if not isinstance(raw_tracks, list):
        return []

    tracks: list[YoutubeCaptionTrack] = []
    for item in raw_tracks:
        if not isinstance(item, dict):
            continue
        raw_url = str(item.get("baseUrl") or "").strip()
        lang_code = str(item.get("languageCode") or "").strip()
        if not raw_url or not lang_code:
            continue
        base_url = html.unescape(raw_url)
        if base_url.startswith("/"):
            base_url = urljoin("https://www.youtube.com", base_url)
        kind = str(item.get("kind") or "").strip().lower()
        vss_id = str(item.get("vssId") or "").strip().lower()
        method = "auto_caption" if (kind == "asr" or vss_id.startswith("a.")) else "human_caption"
        tracks.append(
            YoutubeCaptionTrack(
                base_url=base_url,
                language_code=lang_code,
                method=method,
                name=_extract_track_name(item.get("name")),
            )
        )
    return tracks


def _match_track_for_language(
    tracks: list[YoutubeCaptionTrack],
    pref_lang: str,
) -> YoutubeCaptionTrack | None:
    norm_pref = _normalize_lang_code(pref_lang)
    if not norm_pref:
        return None
    pref_base = _base_lang(norm_pref)

    # 1. Correspondência exata (ex: pt-BR == pt-br)
    for track in tracks:
        if _normalize_lang_code(track.language_code) == norm_pref:
            return track

    # 2. Variante regional do idioma preferido (ex: en -> en-US)
    prefix = f"{norm_pref}-"
    for track in tracks:
        if _normalize_lang_code(track.language_code).startswith(prefix):
            return track

    # 3. Idioma base exato (ex: pt-BR -> pt)
    for track in tracks:
        if _normalize_lang_code(track.language_code) == pref_base:
            return track

    # 4. Outra variante regional com o mesmo idioma base (ex: pt-BR -> pt-PT)
    for track in tracks:
        if _base_lang(_normalize_lang_code(track.language_code)) == pref_base:
            return track

    return None


def select_caption_track(
    caption_tracks: Sequence[YoutubeCaptionTrack],
    preferred_languages: Sequence[str] | None = None,
) -> YoutubeCaptionTrack:
    """Seleciona a melhor faixa de legenda pública: `human_caption` antes de `auto_caption`."""
    if not caption_tracks:
        raise _unsupported_youtube_error(
            f"Este vídeo do YouTube não possui legendas públicas disponíveis. {_FALLBACK_GUIDANCE}"
        )

    prefs = [
        lang.strip()
        for lang in (preferred_languages or DEFAULT_YOUTUBE_PREFERRED_LANGUAGES)
        if lang.strip()
    ]
    if not prefs:
        prefs = list(DEFAULT_YOUTUBE_PREFERRED_LANGUAGES)

    human_tracks = [t for t in caption_tracks if t.method == "human_caption"]
    auto_tracks = [t for t in caption_tracks if t.method == "auto_caption"]

    for group in (human_tracks, auto_tracks):
        for pref in prefs:
            matched = _match_track_for_language(group, pref)
            if matched is not None:
                return matched

    if human_tracks:
        return human_tracks[0]
    return auto_tracks[0]


def _clean_caption_text(raw_text: str) -> str:
    unescaped = html.unescape(raw_text)
    stripped = _XML_TAG_RE.sub(" ", unescaped)
    return _MULTI_SPACE_RE.sub(" ", stripped).strip()


def _finalize_raw_cues(raw_cues: list[tuple[int, int | None, str]]) -> list[SubtitleSegment]:
    """Normaliza lista de `(start_ms, end_ms_or_None, text)` em segmentos válidos e monotônicos."""
    cleaned_cues: list[tuple[int, int | None, str, int]] = []
    for idx, (start_ms, end_ms, text) in enumerate(raw_cues):
        clean = _clean_caption_text(text)
        if not clean:
            continue
        safe_start = max(0, int(start_ms))
        safe_end = int(end_ms) if end_ms is not None else None
        cleaned_cues.append((safe_start, safe_end, clean, idx))

    cleaned_cues.sort(key=lambda item: (item[0], item[3]))
    segments: list[SubtitleSegment] = []
    for pos, (start_ms, end_ms, text, _) in enumerate(cleaned_cues):
        if end_ms is None or end_ms <= start_ms:
            if pos + 1 < len(cleaned_cues) and cleaned_cues[pos + 1][0] > start_ms:
                resolved_end = cleaned_cues[pos + 1][0]
            else:
                resolved_end = start_ms + 2000
        else:
            resolved_end = end_ms
        segments.append(
            SubtitleSegment(
                ordinal=len(segments),
                start_ms=start_ms,
                end_ms=max(start_ms + 1, resolved_end),
                text=text,
            )
        )
    return segments


def _parse_json3_captions(decoded: str) -> list[SubtitleSegment]:
    data = json.loads(decoded)
    events = data.get("events") if isinstance(data, dict) else None
    if not isinstance(events, list):
        return []

    raw_cues: list[tuple[int, int | None, str]] = []
    for event in events:
        if not isinstance(event, dict):
            continue
        segs = event.get("segs")
        if not isinstance(segs, list):
            continue
        text = "".join(str(seg.get("utf8") or "") for seg in segs if isinstance(seg, dict))
        if not text.strip():
            continue
        start_val = event.get("tStartMs")
        if not isinstance(start_val, (int, float)):
            continue
        start_ms = int(round(start_val))
        dur_val = event.get("dDurationMs")
        end_ms = (
            start_ms + int(round(dur_val))
            if isinstance(dur_val, (int, float)) and dur_val > 0
            else None
        )
        raw_cues.append((start_ms, end_ms, text))

    return _finalize_raw_cues(raw_cues)


def _local_xml_tag(tag: str) -> str:
    return tag.split("}", 1)[1].lower() if "}" in tag else tag.lower()


def _parse_xml_captions(body: bytes, decoded: str) -> list[SubtitleSegment]:
    if _XXE_PATTERN.search(body) or _XXE_TEXT_PATTERN.search(decoded):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Legenda XML contém DOCTYPE/ENTITY não permitido (proteção XXE).",
            status_code=422,
        )
    try:
        root = ET.fromstring(decoded)
    except ET.ParseError as exc:
        raise _unsupported_youtube_error(
            "Não foi possível interpretar o arquivo público de legendas do YouTube. "
            f"{_FALLBACK_GUIDANCE}"
        ) from exc

    raw_cues: list[tuple[int, int | None, str]] = []
    for elem in root.iter():
        tag = _local_xml_tag(elem.tag)
        if tag == "text":
            start_str = elem.attrib.get("start")
            if start_str is None:
                continue
            try:
                start_ms = int(round(float(start_str) * 1000.0))
            except ValueError:
                continue
            dur_str = elem.attrib.get("dur")
            end_ms: int | None = None
            if dur_str is not None:
                try:
                    dur_ms = int(round(float(dur_str) * 1000.0))
                    if dur_ms > 0:
                        end_ms = start_ms + dur_ms
                except ValueError:
                    end_ms = None
            text = "".join(elem.itertext())
            raw_cues.append((start_ms, end_ms, text))
        elif tag == "p":
            t_str = elem.attrib.get("t")
            if t_str is None:
                continue
            try:
                start_ms = int(round(float(t_str)))
            except ValueError:
                continue
            d_str = elem.attrib.get("d")
            end_ms = None
            if d_str is not None:
                try:
                    dur_ms = int(round(float(d_str)))
                    if dur_ms > 0:
                        end_ms = start_ms + dur_ms
                except ValueError:
                    end_ms = None
            text = "".join(elem.itertext())
            raw_cues.append((start_ms, end_ms, text))

    return _finalize_raw_cues(raw_cues)


def parse_caption_payload(body: bytes, content_type: str | None = None) -> list[SubtitleSegment]:
    """Faz parsing de legendas do YouTube (XML timedtext/transcript, JSON3 ou WebVTT)."""
    if not body or not body.strip():
        raise _unsupported_youtube_error(
            f"A faixa de legendas pública do YouTube retornou vazia. {_FALLBACK_GUIDANCE}"
        )

    decoded = body.decode("utf-8-sig", errors="replace").strip()
    mime = (content_type or "").split(";", 1)[0].strip().lower()

    if decoded.startswith("WEBVTT") or mime == "text/vtt":
        segments = parse_vtt(decoded)
    elif decoded.startswith("{") or mime == "application/json":
        try:
            segments = _parse_json3_captions(decoded)
        except json.JSONDecodeError as exc:
            raise _unsupported_youtube_error(
                f"Não foi possível interpretar o JSON de legendas do YouTube. {_FALLBACK_GUIDANCE}"
            ) from exc
    else:
        segments = _parse_xml_captions(body, decoded)

    if not segments:
        raise _unsupported_youtube_error(
            "Nenhum trecho válido foi encontrado nas legendas públicas deste vídeo do YouTube. "
            f"{_FALLBACK_GUIDANCE}"
        )
    return segments


def _extract_video_title(player_response: dict[str, Any]) -> str | None:
    video_details = player_response.get("videoDetails")
    if isinstance(video_details, dict):
        title = str(video_details.get("title") or "").strip()
        if title:
            return title
    return None


def fetch_youtube_captions(
    url: str,
    *,
    preferred_languages: Sequence[str] | None = None,
    fetcher: FetcherFn | None = None,
    resolver: ResolverFn | None = None,
    max_html_bytes: int = MAX_YOUTUBE_WATCH_HTML_BYTES,
    max_caption_bytes: int = MAX_YOUTUBE_CAPTION_BYTES,
    timeout_s: float = 15.0,
) -> ExtractedYoutubeTranscript:
    """Busca apenas legendas públicas de um vídeo do YouTube via cliente HTTP anti-SSRF."""
    safe_input = validate_safe_public_url(url, resolver=resolver)
    canonical_url, video_id = normalize_youtube_url(safe_input)

    _, html_body, _ = safe_fetch_with_redirects(
        canonical_url,
        fetcher=fetcher,
        resolver=resolver,
        max_bytes=max_html_bytes,
        timeout_s=timeout_s,
        allowed_hosts=YOUTUBE_ALLOWED_HOSTS,
    )
    html_text = html_body.decode("utf-8", errors="replace")
    player_response = extract_player_response(html_text)
    validate_playability(player_response)

    tracks = _extract_caption_tracks(player_response)
    selected_track = select_caption_track(tracks, preferred_languages=preferred_languages)

    _, caption_body, caption_headers = safe_fetch_with_redirects(
        selected_track.base_url,
        fetcher=fetcher,
        resolver=resolver,
        max_bytes=max_caption_bytes,
        timeout_s=timeout_s,
        allowed_hosts=YOUTUBE_ALLOWED_HOSTS,
    )
    segments = parse_caption_payload(caption_body, caption_headers.get("content-type"))
    cleaned_text = "\n".join(seg.text for seg in segments)
    title = _extract_video_title(player_response)

    return ExtractedYoutubeTranscript(
        video_id=video_id,
        canonical_url=canonical_url,
        title=title,
        language=selected_track.language_code,
        method=selected_track.method,
        segments=segments,
        cleaned_text=cleaned_text,
    )


def youtube_transcript_to_snapshot_bytes(extracted: ExtractedYoutubeTranscript) -> bytes:
    """Serializa a transcrição do YouTube como snapshot de texto simples UTF-8 para o BlobStore."""
    parts: list[str] = []
    if extracted.title:
        parts.append(f"# {extracted.title}")
    parts.append(extracted.cleaned_text)
    return ("\n\n".join(parts) + "\n").encode("utf-8")


__all__: list[str] = [
    "DEFAULT_YOUTUBE_PREFERRED_LANGUAGES",
    "MAX_YOUTUBE_CAPTION_BYTES",
    "MAX_YOUTUBE_WATCH_HTML_BYTES",
    "YOUTUBE_ALLOWED_HOSTS",
    "YOUTUBE_FALLBACK_ALTERNATIVES",
    "ExtractedYoutubeTranscript",
    "YoutubeCaptionTrack",
    "extract_player_response",
    "extract_youtube_video_id",
    "fetch_youtube_captions",
    "is_youtube_host",
    "normalize_youtube_url",
    "parse_caption_payload",
    "select_caption_track",
    "validate_playability",
    "youtube_transcript_to_snapshot_bytes",
]
