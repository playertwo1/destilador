"""Validador de prova canônica e formatação de timestamps (§5.3, §8, AC-06)."""

from __future__ import annotations

import json
from typing import Any

from packages.domain.lenses import ExtractedInsightDraft, TimestampPrecision


def format_ms_timestamp(ms: int) -> str:
    """Formata milissegundos para `MM:SS` ou `H:MM:SS` (ex.: 3433000 -> '57:13')."""
    if isinstance(ms, bool) or not isinstance(ms, int) or ms < 0:
        raise ValueError(f"Timestamp em milissegundos inválido: {ms!r}")

    total_seconds = ms // 1000
    hours, rem = divmod(total_seconds, 3600)
    minutes, seconds = divmod(rem, 60)
    if hours > 0:
        return f"{hours}:{minutes:02d}:{seconds:02d}"
    return f"{minutes:02d}:{seconds:02d}"


def format_ms_range(start_ms: int, end_ms: int) -> str:
    """Formata intervalo em milissegundos no padrão da §8 (ex.: '57:13–57:21')."""
    return f"{format_ms_timestamp(start_ms)}–{format_ms_timestamp(end_ms)}"


def has_word_times(raw_json: str | None) -> bool:
    """Verifica se uma string JSON de marcações por palavra representa dados não vazios."""
    if not raw_json:
        return False
    stripped = raw_json.strip()
    if not stripped or stripped in ("[]", "null", "{}"):
        return False
    try:
        parsed = json.loads(stripped)
    except json.JSONDecodeError:
        return False
    return bool(parsed)


def _has_non_empty_word_times(segment: dict[str, Any]) -> bool:
    """Verifica se o segmento canônico contém marcações de tempo por palavra."""
    if segment.get("has_word_times"):
        return True

    raw_word_times = segment.get("word_times")
    if isinstance(raw_word_times, (list, tuple)) and len(raw_word_times) > 0:
        return True

    raw_json = segment.get("word_times_json")
    if not raw_json:
        return False
    if isinstance(raw_json, (list, tuple)):
        return len(raw_json) > 0
    if isinstance(raw_json, str):
        return has_word_times(raw_json)
    return False


def derive_precision(transcript_method: str, has_word_times: bool) -> TimestampPrecision:
    """Deriva a precisão do timestamp exclusivamente dos metadados da transcrição."""
    if has_word_times:
        return TimestampPrecision("word")
    if transcript_method in ("human_caption", "auto_caption"):
        return TimestampPrecision("subtitle_segment")
    return TimestampPrecision("segment")


def _extract_draft_quote_map(draft: ExtractedInsightDraft) -> dict[str, str]:
    """Extrai citações opcionais sugeridas pelo rascunho para conferência literal."""
    quote_map: dict[str, str] = {}
    quotes = getattr(draft, "quotes", None)
    if isinstance(quotes, dict):
        for seg_id, text in quotes.items():
            if isinstance(seg_id, str) and isinstance(text, str) and text.strip():
                quote_map[seg_id] = text.strip()

    evidence_quotes = getattr(draft, "evidence_quotes", None)
    if isinstance(evidence_quotes, dict):
        for seg_id, text in evidence_quotes.items():
            if isinstance(seg_id, str) and isinstance(text, str) and text.strip():
                quote_map[seg_id] = text.strip()

    return quote_map


def select_canonical_quote(
    segment_text: str,
    candidate_quote: str | None,
) -> str:
    """Retorna citação fiel ao segmento canônico (nunca inventa nem extrapola texto)."""
    canonical = segment_text.strip()
    if not candidate_quote:
        return canonical

    cleaned = candidate_quote.strip()
    if not cleaned:
        return canonical

    # Só aceita recorte se for substring exata (ignorando diferenças simples de caixa/espaços)
    if cleaned in canonical:
        return cleaned
    return canonical


def validate_and_anchor_insight(
    draft: ExtractedInsightDraft,
    transcript_id: str,
    source_id: str,
    canonical_segments: dict[str, dict[str, Any]],
    transcript_method: str,
) -> tuple[bool, list[dict[str, Any]], str | None]:
    """Valida e ancora cada evidência exclusivamente em segmentos canônicos.

    Regras (AC-06 / §5.3):
    - Todo `segment_id` deve existir em `canonical_segments`.
    - Deve pertencer à mesma `transcript_id` e `source_id`.
    - Deve possuir `start_ms >= 0` e `end_ms > start_ms`.
    - Timestamps, `source_id`, `timestamp_precision` e `quote` são derivados
      exclusivamente do segmento canônico (nunca de valores livres do LLM).
    """
    evidence_ids = list(getattr(draft, "evidence_ids", None) or [])
    if not evidence_ids:
        return (False, [], "Nenhuma evidência informada.")

    quote_map = _extract_draft_quote_map(draft)
    fallback_single_quote = getattr(draft, "quote", None)
    if not isinstance(fallback_single_quote, str):
        fallback_single_quote = None

    seen: set[str] = set()
    anchored: list[dict[str, Any]] = []

    for seg_id in evidence_ids:
        if not isinstance(seg_id, str) or not seg_id.strip():
            return (False, [], f"Identificador de segmento inválido: {seg_id!r}")
        if seg_id in seen:
            continue
        seen.add(seg_id)

        seg = canonical_segments.get(seg_id)
        if seg is None:
            return (False, [], f"Segmento inexistente na transcrição canônica: {seg_id}")

        seg_transcript_id = seg.get("transcript_id")
        if seg_transcript_id is not None and seg_transcript_id != transcript_id:
            return (
                False,
                [],
                f"Segmento {seg_id} pertence a outra transcrição ({seg_transcript_id}).",
            )

        seg_source_id = seg.get("source_id")
        if seg_source_id is not None and seg_source_id != source_id:
            return (
                False,
                [],
                f"Segmento {seg_id} pertence a outra fonte ({seg_source_id}).",
            )

        start_ms = seg.get("start_ms")
        end_ms = seg.get("end_ms")
        if (
            isinstance(start_ms, bool)
            or isinstance(end_ms, bool)
            or not isinstance(start_ms, int)
            or not isinstance(end_ms, int)
            or start_ms < 0
            or end_ms <= start_ms
        ):
            return (
                False,
                [],
                f"Intervalo de tempo inválido no segmento {seg_id}: {start_ms!r}-{end_ms!r}",
            )

        has_words = _has_non_empty_word_times(seg)
        precision = derive_precision(transcript_method, has_words)

        candidate_quote = quote_map.get(seg_id)
        if candidate_quote is None and len(evidence_ids) == 1:
            candidate_quote = fallback_single_quote
        quote = select_canonical_quote(str(seg.get("text", "")), candidate_quote)

        anchored.append(
            {
                "segment_id": seg_id,
                "transcript_id": transcript_id,
                "source_id": source_id,
                "start_ms": start_ms,
                "end_ms": end_ms,
                "timestamp_precision": str(precision),
                "quote": quote,
                "formatted_range": format_ms_range(start_ms, end_ms),
                "position": len(anchored),
            }
        )

    return (True, anchored, None)
