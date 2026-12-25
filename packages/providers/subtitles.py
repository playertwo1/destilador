"""Parser estrito de legendas SRT/VTT e persistência atômica de transcrições."""

from __future__ import annotations

import hashlib
import html
import json
import re
from dataclasses import dataclass
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database

_TAG_RE = re.compile(
    r"(?:"
    r"</(?:i|b|u|s|font|c|v|lang|ruby|rt)\s*>"
    r"|<\d{2}:\d{2}(?::\d{2})?\.\d{3}>"
    r"|<font(?:\s+[a-zA-Z_:][\w:.-]*\s*=\s*[^>]*|\s*)>"
    r"|<lang(?:\s+[^>]*)?>"
    r"|<(?:c|v)(?:\.[A-Za-z0-9_-]+)*(?:\s+[^>]*)?>"
    r"|<(?:i|b|u|s|ruby|rt)(?:>|(?:\.[A-Za-z0-9_-]+)+(?:\s+[^>]*)?>|\s+[a-zA-Z_:][\w:.-]*\s*=\s*[^>]*>)"
    r")",
    re.IGNORECASE,
)
_MULTI_SPACE_RE = re.compile(r"[ \t]+")
_SRT_TIME_RE = re.compile(r"^(\d{2,}):([0-5]\d):([0-5]\d),(\d{3})$")
_VTT_TIME_FULL_RE = re.compile(r"^(\d{2,}):([0-5]\d):([0-5]\d)\.(\d{3})$")
_VTT_TIME_SHORT_RE = re.compile(r"^([0-5]\d):([0-5]\d)\.(\d{3})$")
_VTT_HEADER_RE = re.compile(r"^WEBVTT(?:[ \t].*)?$")
_INDEX_LINE_RE = re.compile(r"^\d+$")
_VALID_METHODS = frozenset({"human_caption", "auto_caption", "asr"})


@dataclass(frozen=True, slots=True)
class SubtitleSegment:
    """Segmento de legenda com offsets inteiros em milissegundos."""

    ordinal: int
    start_ms: int
    end_ms: int
    text: str


def _validation_error(message: str) -> DestiladorError:
    return DestiladorError(
        ErrorCode.VALIDATION_ERROR,
        message,
        status_code=422,
    )


def _normalize_text(raw: str) -> str:
    cleaned = raw.lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n")
    return cleaned


def _clean_cue_text(lines: list[str]) -> str:
    joined = " ".join(line.strip() for line in lines if line.strip())
    stripped = _TAG_RE.sub("", joined)
    unescaped = html.unescape(stripped)
    return _MULTI_SPACE_RE.sub(" ", unescaped).strip()


def _parse_srt_timestamp(token: str) -> int:
    match = _SRT_TIME_RE.match(token.strip())
    if not match:
        raise _validation_error(f"Timestamp SRT inválido: '{token}'.")
    hours, minutes, seconds, millis = (int(group) for group in match.groups())
    return (((hours * 60) + minutes) * 60 + seconds) * 1000 + millis


def _parse_vtt_timestamp(token: str) -> int:
    value = token.strip()
    match_full = _VTT_TIME_FULL_RE.match(value)
    if match_full:
        hours, minutes, seconds, millis = (int(group) for group in match_full.groups())
        return (((hours * 60) + minutes) * 60 + seconds) * 1000 + millis
    match_short = _VTT_TIME_SHORT_RE.match(value)
    if match_short:
        minutes, seconds, millis = (int(group) for group in match_short.groups())
        return (minutes * 60 + seconds) * 1000 + millis
    raise _validation_error(f"Timestamp VTT inválido: '{token}'.")


def parse_srt(text: str) -> list[SubtitleSegment]:
    """Faz parsing estrito de arquivo SRT preservando offsets em milissegundos."""
    if not isinstance(text, str):
        raise _validation_error("Conteúdo SRT deve ser texto UTF-8.")
    normalized = _normalize_text(text).strip()
    if not normalized:
        raise _validation_error("Arquivo SRT vazio.")

    blocks = re.split(r"\n{2,}", normalized)
    segments: list[SubtitleSegment] = []
    prev_start_ms: int | None = None

    for block_idx, block in enumerate(blocks):
        lines = [line.strip() for line in block.split("\n") if line.strip()]
        if not lines:
            continue

        cursor = 0
        if "-->" not in lines[0]:
            if _INDEX_LINE_RE.match(lines[0]) and len(lines) >= 2 and "-->" in lines[1]:
                cursor = 1
            else:
                raise _validation_error(f"Bloco SRT malformado no índice {block_idx + 1}.")

        time_line = lines[cursor]
        parts = time_line.split("-->")
        if len(parts) != 2:
            raise _validation_error(f"Linha de tempo SRT inválida: '{time_line}'.")

        start_ms = _parse_srt_timestamp(parts[0])
        end_token = parts[1].strip().split()[0] if parts[1].strip() else ""
        end_ms = _parse_srt_timestamp(end_token)
        if start_ms < 0 or end_ms <= start_ms:
            raise _validation_error(
                f"Intervalo de tempo SRT inválido: {start_ms} -> {end_ms}."
            )
        if prev_start_ms is not None and start_ms < prev_start_ms:
            raise _validation_error(
                f"Cues SRT fora de ordem: {start_ms} < {prev_start_ms}."
            )

        cue_text = _clean_cue_text(lines[cursor + 1 :])
        if not cue_text:
            raise _validation_error(f"Bloco SRT {block_idx + 1} sem texto válido.")

        prev_start_ms = start_ms
        segments.append(
            SubtitleSegment(
                ordinal=len(segments),
                start_ms=start_ms,
                end_ms=end_ms,
                text=cue_text,
            )
        )

    if not segments:
        raise _validation_error("Nenhum segmento SRT válido encontrado.")
    return segments


def parse_vtt(text: str) -> list[SubtitleSegment]:
    """Faz parsing estrito de arquivo WebVTT preservando offsets em milissegundos."""
    if not isinstance(text, str):
        raise _validation_error("Conteúdo VTT deve ser texto UTF-8.")
    normalized = _normalize_text(text).strip()
    if not normalized:
        raise _validation_error("Arquivo VTT vazio.")

    blocks = re.split(r"\n{2,}", normalized)
    header_lines = blocks[0].split("\n")
    first_line = header_lines[0].strip()
    if not _VTT_HEADER_RE.match(first_line):
        raise _validation_error("Cabeçalho WEBVTT ausente ou inválido.")

    segments: list[SubtitleSegment] = []
    prev_start_ms: int | None = None

    for block_idx, block in enumerate(blocks[1:], start=1):
        lines = [line.strip() for line in block.split("\n") if line.strip()]
        if not lines:
            continue

        # Ignora blocos de metadados válidos do padrão WebVTT.
        if (
            lines[0].startswith("NOTE")
            or lines[0] == "STYLE"
            or lines[0] == "REGION"
        ):
            continue

        cursor = 0
        if "-->" not in lines[0]:
            if len(lines) >= 2 and "-->" in lines[1]:
                cursor = 1
            else:
                raise _validation_error(f"Cue VTT malformado no bloco {block_idx}.")

        time_line = lines[cursor]
        parts = time_line.split("-->")
        if len(parts) != 2:
            raise _validation_error(f"Linha de tempo VTT inválida: '{time_line}'.")

        start_ms = _parse_vtt_timestamp(parts[0])
        end_token = parts[1].strip().split()[0] if parts[1].strip() else ""
        end_ms = _parse_vtt_timestamp(end_token)
        if start_ms < 0 or end_ms <= start_ms:
            raise _validation_error(
                f"Intervalo de tempo VTT inválido: {start_ms} -> {end_ms}."
            )
        if prev_start_ms is not None and start_ms < prev_start_ms:
            raise _validation_error(
                f"Cues VTT fora de ordem: {start_ms} < {prev_start_ms}."
            )

        cue_text = _clean_cue_text(lines[cursor + 1 :])
        if not cue_text:
            raise _validation_error(f"Cue VTT {block_idx} sem texto válido.")

        prev_start_ms = start_ms
        segments.append(
            SubtitleSegment(
                ordinal=len(segments),
                start_ms=start_ms,
                end_ms=end_ms,
                text=cue_text,
            )
        )

    if not segments:
        raise _validation_error("Nenhum segmento VTT válido encontrado.")
    return segments


def parse_subtitles(text: str, fmt: str) -> list[SubtitleSegment]:
    """Despacha o parsing de legenda conforme o formato informado (`srt` ou `vtt`)."""
    normalized_fmt = fmt.strip().lower().lstrip(".")
    if normalized_fmt == "srt":
        return parse_srt(text)
    if normalized_fmt == "vtt":
        return parse_vtt(text)
    raise _validation_error(f"Formato de legenda não suportado: '{fmt}'.")


def persist_subtitle_transcript(
    db: Database,
    source_id: str,
    segments: list[SubtitleSegment],
    language: str,
    method: str = "human_caption",
    model_name: str = "subtitle-parser",
) -> dict[str, Any]:
    """Persiste `transcripts` e `segments` em transação atômica evitando ASR."""
    if not segments:
        raise _validation_error("Lista de segmentos de legenda não pode ser vazia.")
    if method not in _VALID_METHODS:
        raise _validation_error(f"Método de transcrição inválido: '{method}'.")

    canonical_payload = [
        {
            "ordinal": seg.ordinal,
            "start_ms": seg.start_ms,
            "end_ms": seg.end_ms,
            "text": seg.text,
        }
        for seg in segments
    ]
    content_hash = hashlib.sha256(
        json.dumps(canonical_payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    ).hexdigest()
    duration_ms = max(seg.end_ms for seg in segments)
    transcript_id = new_uuid()
    created_at = utc_now_iso()
    asr_skipped = method in ("human_caption", "auto_caption")
    quality_flags_json = json.dumps({"asr_skipped": asr_skipped}, ensure_ascii=False)

    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                transcript_id,
                source_id,
                method,
                model_name,
                "1.0",
                language,
                content_hash,
                duration_ms,
                quality_flags_json,
                created_at,
            ),
        )
        src_row = conn.execute(
            "SELECT deleted_at FROM sources WHERE id = ?",
            (source_id,),
        ).fetchone()
        source_is_deleted = src_row is None or src_row["deleted_at"] is not None
        for seg in segments:
            seg_id = new_uuid()
            conn.execute(
                """
                INSERT INTO segments (
                    id, transcript_id, ordinal, start_ms, end_ms, text, speaker, word_times_json
                )
                VALUES (?, ?, ?, ?, ?, ?, NULL, NULL)
                """,
                (
                    seg_id,
                    transcript_id,
                    seg.ordinal,
                    seg.start_ms,
                    seg.end_ms,
                    seg.text,
                ),
            )
            if not source_is_deleted:
                conn.execute(
                    """
                    INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                    VALUES ('segment', ?, ?, '', ?)
                    """,
                    (seg_id, source_id, seg.text),
                )
        conn.execute(
            """
            UPDATE sources
            SET duration_ms = COALESCE(duration_ms, ?)
            WHERE id = ?
            """,
            (duration_ms, source_id),
        )

    return {
        "id": transcript_id,
        "transcript_id": transcript_id,
        "source_id": source_id,
        "method": method,
        "model_name": model_name,
        "language": language,
        "content_hash": content_hash,
        "duration_ms": duration_ms,
        "segment_count": len(segments),
        "asr_skipped": asr_skipped,
        "created_at": created_at,
    }
