"""Chunking semântico de segmentos (800-1200 tokens com overlap) e persistência SQLite."""

from __future__ import annotations

import hashlib
import math
from dataclasses import dataclass
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid
from packages.storage.db import Database


@dataclass(frozen=True, slots=True)
class ChunkDraft:
    """Rascunho de chunk semântico com mapeamento exato de `segment_id`s."""

    ordinal: int
    segment_ids: list[str]
    text: str
    token_count: int
    text_hash: str


def estimate_tokens(text: str) -> int:
    """Estima contagem de tokens de forma determinística (~1.3 tokens por palavra)."""
    words = text.split()
    if not words:
        return 0
    return max(1, math.ceil(len(words) * 1.3))


def _sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _build_draft(ordinal: int, items: list[tuple[str, str, int]]) -> ChunkDraft:
    segment_ids = [seg_id for seg_id, _, _ in items]
    text = " ".join(seg_text for _, seg_text, _ in items if seg_text).strip()
    token_count = sum(tok for _, _, tok in items)
    return ChunkDraft(
        ordinal=ordinal,
        segment_ids=segment_ids,
        text=text,
        token_count=token_count,
        text_hash=_sha256_text(text),
    )


def chunk_segments(
    segments: list[dict[str, Any]],
    target_tokens: int = 1000,
    min_tokens: int = 800,
    max_tokens: int = 1200,
    overlap_tokens: int = 120,
) -> list[ChunkDraft]:
    """Agrupa segmentos em chunks semânticos preservando 100% dos `segment_id`s (§5.2)."""
    if min_tokens <= 0 or target_tokens < min_tokens or max_tokens < target_tokens:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            (
                "Parâmetros de chunking inválidos: "
                "exija 0 < min_tokens <= target_tokens <= max_tokens."
            ),
            status_code=422,
        )
    if overlap_tokens < 0 or overlap_tokens >= min_tokens:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "overlap_tokens deve ser >= 0 e menor que min_tokens.",
            status_code=422,
        )

    if not segments:
        return []

    items: list[tuple[str, str, int]] = []
    for seg in segments:
        seg_id = str(seg["id"])
        text = str(seg.get("text", "")).strip()
        tok = estimate_tokens(text)
        items.append((seg_id, text, tok))

    chunks: list[ChunkDraft] = []
    current: list[tuple[str, str, int]] = []
    current_tokens = 0

    for item in items:
        seg_id, text, tok = item

        # Segmento individual acima de max_tokens: nunca cortar nem descartar silenciosamente.
        if tok > max_tokens:
            if current:
                chunks.append(_build_draft(len(chunks), current))
                current = []
                current_tokens = 0
            chunks.append(_build_draft(len(chunks), [(seg_id, text, tok)]))
            continue

        would_exceed_max = current_tokens + tok > max_tokens
        reached_target = current_tokens >= target_tokens
        if current and (would_exceed_max or (reached_target and current_tokens >= min_tokens)):
            chunks.append(_build_draft(len(chunks), current))

            # Seleciona cauda de overlap sem travar progresso.
            overlap: list[tuple[str, str, int]] = []
            overlap_sum = 0
            if overlap_tokens > 0:
                for prev_item in reversed(current):
                    if len(overlap) + 1 >= len(current):
                        break
                    if overlap_sum + prev_item[2] > overlap_tokens and overlap:
                        break
                    if overlap_sum + prev_item[2] + tok > max_tokens:
                        break
                    overlap.insert(0, prev_item)
                    overlap_sum += prev_item[2]
                    if overlap_sum >= overlap_tokens:
                        break

            current = [*overlap, (seg_id, text, tok)]
            current_tokens = overlap_sum + tok
        else:
            current.append((seg_id, text, tok))
            current_tokens += tok

    if current:
        chunks.append(_build_draft(len(chunks), current))

    return chunks


def persist_chunks(
    db: Database,
    transcript_id: str,
    chunks: list[ChunkDraft],
) -> list[dict[str, Any]]:
    """Persiste `chunks` e `chunk_segments` atomicamente com hash SHA-256."""
    persisted: list[dict[str, Any]] = []
    with db.connect() as conn:
        # Remove chunks anteriores do mesmo transcript para manter reprocessamento idempotente.
        conn.execute("DELETE FROM chunks WHERE transcript_id = ?", (transcript_id,))
        for chunk in chunks:
            chunk_id = new_uuid()
            conn.execute(
                """
                INSERT INTO chunks (id, transcript_id, ordinal, text_hash, token_count)
                VALUES (?, ?, ?, ?, ?)
                """,
                (
                    chunk_id,
                    transcript_id,
                    chunk.ordinal,
                    chunk.text_hash,
                    chunk.token_count,
                ),
            )
            for position, seg_id in enumerate(chunk.segment_ids):
                conn.execute(
                    """
                    INSERT INTO chunk_segments (chunk_id, segment_id, position)
                    VALUES (?, ?, ?)
                    """,
                    (chunk_id, seg_id, position),
                )
            persisted.append(
                {
                    "id": chunk_id,
                    "transcript_id": transcript_id,
                    "ordinal": chunk.ordinal,
                    "text_hash": chunk.text_hash,
                    "token_count": chunk.token_count,
                    "segment_ids": list(chunk.segment_ids),
                }
            )
    return persisted
