"""Busca FTS5 com símbolos, fusão RRF opcional e purge seguro (§7, §9, AC-10, AC-13)."""

from __future__ import annotations

import heapq
import json
import math
import re
import sqlite3
import sys
from array import array
from pathlib import Path
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.proof import format_ms_range
from packages.storage.blobs import BlobStore
from packages.storage.db import SQLITE_IN_CHUNK_SIZE, Database, chunked
from packages.storage.repositories import resolve_group_scope

TOP_K_PER_CHANNEL = 30
RRF_K = 60
MAX_SEARCH_LIMIT = 50
_SNIPPET_MAX_CHARS = 240

# Caracteres/símbolos não tokenizados adequadamente por FTS5 `unicode61`
# ou que carregam semântica especial em código/CLI (ex.: C++, C#, pytest -q, >= 3.12).
_CODE_SYMBOL_RE = re.compile(r"[+#=<>!@$%^&*/\\|\[\]{}~`]")
_FLAG_TOKEN_RE = re.compile(r"(?:^|\s)-[A-Za-z0-9_]")
_WORD_TOKEN_RE = re.compile(r"\w+", flags=re.UNICODE)
_WHITESPACE_RE = re.compile(r"\s+")


def _strip_outer_balanced_quotes(text: str) -> str:
    stripped = text.strip()
    if len(stripped) >= 2 and stripped[0] == stripped[-1] and stripped[0] in ('"', "'"):
        inner = stripped[1:-1].strip()
        if inner:
            return inner
    return stripped


def _needs_symbol_fallback(query: str) -> bool:
    """Detecta consultas com símbolos de código ou flags ignoradas pelo `unicode61`."""
    cleaned = _strip_outer_balanced_quotes(query)
    if _CODE_SYMBOL_RE.search(cleaned):
        return True
    if _FLAG_TOKEN_RE.search(cleaned):
        return True
    return False


def _build_safe_fts_query(query: str) -> str:
    """Sanitiza a consulta para sintaxe FTS5 segura (sem erros de parser).

    Aspas não fechadas, operadores soltos (OR/AND/NOT/NEAR) e pontuação são
    neutralizados envolvendo cada token válido em aspas duplas literais.
    """
    tokens = _WORD_TOKEN_RE.findall(query)
    if not tokens:
        return ""
    quoted = ['"' + tok.replace('"', '""') + '"' for tok in tokens]
    return " ".join(quoted)


def _escape_like(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _normalize_whitespace(text: str) -> str:
    return _WHITESPACE_RE.sub(" ", text).strip()


def _make_snippet(title: str, body: str, query: str, max_chars: int = _SNIPPET_MAX_CHARS) -> str:
    source_text = _normalize_whitespace(body or title or "")
    if not source_text:
        return ""
    if len(source_text) <= max_chars:
        return source_text

    needle = _strip_outer_balanced_quotes(query).lower()
    lower_text = source_text.lower()
    idx = lower_text.find(needle) if needle else -1
    if idx < 0:
        for tok in _WORD_TOKEN_RE.findall(needle):
            if len(tok) >= 2:
                idx = lower_text.find(tok)
                if idx >= 0:
                    break

    if idx < 0:
        return source_text[: max_chars - 1].rstrip() + "…"

    half = max_chars // 2
    start = max(0, idx - half)
    end = min(len(source_text), start + max_chars)
    start = max(0, end - max_chars)
    snippet = source_text[start:end].strip()
    if start > 0:
        snippet = "…" + snippet
    if end < len(source_text):
        snippet = snippet + "…"
    return snippet


def _validate_vector(vector: Any, *, field_name: str = "vector") -> list[float]:
    if not isinstance(vector, (list, tuple)) or len(vector) == 0:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"{field_name} deve ser uma lista não vazia de números.",
            status_code=422,
        )
    result: list[float] = []
    for value in vector:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"{field_name} deve conter apenas valores numéricos.",
                status_code=422,
            )
        fval = float(value)
        if not math.isfinite(fval):
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"{field_name} não pode conter NaN ou infinito.",
                status_code=422,
            )
        result.append(fval)
    return result


def _encode_normalized_vector(vector: list[float]) -> tuple[bytes, float]:
    """Codifica vetor normalizado (L2) em float32 little-endian retornando `(blob, norm)`."""
    norm = math.sqrt(sum(v * v for v in vector))
    if norm == 0.0:
        arr = array("f", [0.0] * len(vector))
    else:
        inv_norm = 1.0 / norm
        arr = array("f", (v * inv_norm for v in vector))
    if sys.byteorder != "little":
        arr.byteswap()
    return arr.tobytes(), norm


try:
    import numpy as _np
except ImportError:
    _np = None

_SCORE_BATCH_SIZE = 1024


def _decode_float32_blob(blob: bytes | memoryview) -> array[float]:
    arr = array("f")
    arr.frombytes(blob)
    if sys.byteorder != "little":
        arr.byteswap()
    return arr


_MATH_SUMPROD = getattr(math, "sumprod", None)


def _sumprod(vec_a: Any, vec_b: Any) -> float:
    if _MATH_SUMPROD is not None:
        return float(_MATH_SUMPROD(vec_a, vec_b))
    return float(sum(a * b for a, b in zip(vec_a, vec_b, strict=False)))


def _dot_product(vec_a: array[float], vec_b: array[float]) -> float:
    return _sumprod(vec_a, vec_b)


def _resolve_entity_source_id(
    conn: sqlite3.Connection,
    entity_type: str,
    entity_id: str,
) -> str | None:
    if entity_type == "source":
        return entity_id
    if entity_type == "segment":
        row = conn.execute(
            """
            SELECT tr.source_id
            FROM segments seg
            JOIN transcripts tr ON tr.id = seg.transcript_id
            WHERE seg.id = ?
            """,
            (entity_id,),
        ).fetchone()
        return str(row["source_id"]) if row is not None else None
    if entity_type == "insight":
        row = conn.execute(
            """
            SELECT r.source_id
            FROM insights ins
            JOIN runs r ON r.id = ins.run_id
            WHERE ins.id = ?
            """,
            (entity_id,),
        ).fetchone()
        return str(row["source_id"]) if row is not None else None
    if entity_type == "highlight":
        row = conn.execute(
            "SELECT source_id FROM transcript_highlights WHERE id = ?",
            (entity_id,),
        ).fetchone()
        return str(row["source_id"]) if row is not None else None
    return None


def _cosine_similarity(vec_a: list[float], vec_b: list[float]) -> float:
    if len(vec_a) != len(vec_b) or not vec_a:
        return 0.0
    dot = _sumprod(vec_a, vec_b)
    norm_a = _sumprod(vec_a, vec_a)
    norm_b = _sumprod(vec_b, vec_b)
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return dot / (math.sqrt(norm_a) * math.sqrt(norm_b))


def upsert_embedding(
    db: Database,
    entity_type: str,
    entity_id: str,
    model_id: str,
    vector: list[float],
    *,
    source_id: str | None = None,
) -> None:
    """Insere ou atualiza um embedding associado estritamente a `model_id` (§7)."""
    clean_type = (entity_type or "").strip()
    clean_id = (entity_id or "").strip()
    clean_model = (model_id or "").strip()
    if not clean_type or not clean_id or not clean_model:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "entity_type, entity_id e model_id são obrigatórios.",
            status_code=422,
        )

    validated = _validate_vector(vector, field_name="vector")
    vector_blob, vector_norm = _encode_normalized_vector(validated)
    vector_ref = json.dumps(validated, separators=(",", ":"))
    dimension = len(validated)
    now = utc_now_iso()

    with db.connect() as conn:
        resolved_source_id = (
            source_id.strip()
            if isinstance(source_id, str) and source_id.strip()
            else _resolve_entity_source_id(conn, clean_type, clean_id)
        )
        conn.execute(
            """
            INSERT INTO embeddings (
                id, entity_type, entity_id, model_id, dimension,
                vector_ref, vector_blob, vector_norm, source_id, created_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (entity_type, entity_id, model_id) DO UPDATE SET
                dimension = excluded.dimension,
                vector_ref = excluded.vector_ref,
                vector_blob = excluded.vector_blob,
                vector_norm = excluded.vector_norm,
                source_id = COALESCE(excluded.source_id, embeddings.source_id),
                created_at = excluded.created_at
            """,
            (
                new_uuid(),
                clean_type,
                clean_id,
                clean_model,
                dimension,
                vector_ref,
                vector_blob,
                vector_norm,
                resolved_source_id,
                now,
            ),
        )


def _build_scope_clauses(
    *,
    alias_source_id: str,
    alias_entity_type: str,
    scope_source_ids: list[str] | None,
    lens_id: str | None,
    language: str | None,
    kind: str | None,
    entity_type: str | None,
) -> tuple[list[str], list[Any]]:
    clauses: list[str] = [
        "src.id IS NOT NULL",
        "src.deleted_at IS NULL",
        # Nunca retornar insights rejeitados
        f"({alias_entity_type} != 'insight' OR (ins.id IS NOT NULL AND ins.status = 'valid'))",
        f"({alias_entity_type} != 'highlight' OR hl.id IS NOT NULL)",
    ]
    params: list[Any] = []

    if scope_source_ids is not None:
        placeholders = ",".join("?" for _ in scope_source_ids)
        clauses.append(f"{alias_source_id} IN ({placeholders})")
        params.extend(scope_source_ids)

    if language is not None:
        clean_lang = language.strip().lower()
        if clean_lang:
            clauses.append("(LOWER(src.language) = ? OR LOWER(src.language) LIKE ? ESCAPE '\\')")
            params.extend([clean_lang, f"{_escape_like(clean_lang)}-%"])

    if entity_type is not None:
        clauses.append(f"{alias_entity_type} = ?")
        params.append(entity_type)

    if lens_id is not None:
        clean_lens = lens_id.strip()
        clauses.append(f"({alias_entity_type} = 'insight' AND (r.lens_id = ? OR l.key = ?))")
        params.extend([clean_lens, clean_lens])

    if kind is not None:
        clauses.append(f"({alias_entity_type} = 'insight' AND ins.kind = ?)")
        params.append(kind)

    return clauses, params


_ENRICHED_FROM_FTS = """
FROM search_fts f
JOIN sources src ON src.id = f.source_id
LEFT JOIN segments seg ON f.entity_type = 'segment' AND seg.id = f.entity_id
LEFT JOIN transcripts tr ON tr.id = seg.transcript_id
LEFT JOIN insights ins ON f.entity_type = 'insight' AND ins.id = f.entity_id
LEFT JOIN runs r ON r.id = ins.run_id
LEFT JOIN lenses l ON l.id = r.lens_id
LEFT JOIN transcript_highlights hl ON f.entity_type = 'highlight' AND hl.id = f.entity_id
"""


def _format_hit_from_row(
    row: sqlite3.Row,
    *,
    query: str,
    evidence_meta: dict[str, dict[str, Any]],
) -> dict[str, Any]:
    ent_type = str(row["entity_type"])
    ent_id = str(row["entity_id"])
    title = str(row["title"] or "")
    body = str(row["body"] or "")

    segment_id: str | None = None
    start_ms: int | None = None
    end_ms: int | None = None
    formatted_range: str | None = None

    if ent_type == "segment":
        segment_id = ent_id
        if row["start_ms"] is not None and row["end_ms"] is not None:
            start_ms = int(row["start_ms"])
            end_ms = int(row["end_ms"])
            formatted_range = format_ms_range(start_ms, end_ms)
    elif ent_type == "highlight":
        hl_seg = row["highlight_segment_id"]
        if hl_seg is not None:
            segment_id = str(hl_seg)
        if row["highlight_start_ms"] is not None and row["highlight_end_ms"] is not None:
            start_ms = int(row["highlight_start_ms"])
            end_ms = int(row["highlight_end_ms"])
            formatted_range = format_ms_range(start_ms, end_ms)
    elif ent_type == "insight" and ent_id in evidence_meta:
        ev = evidence_meta[ent_id]
        segment_id = ev["segment_id"]
        start_ms = ev["start_ms"]
        end_ms = ev["end_ms"]
        formatted_range = format_ms_range(start_ms, end_ms)

    return {
        "entity_type": ent_type,
        "entity_id": ent_id,
        "source_id": str(row["source_id"]),
        "source_title": str(row["source_title"]),
        "source_language": str(row["source_language"]),
        "title": title,
        "snippet": _make_snippet(title, body, query),
        "segment_id": segment_id,
        "start_ms": start_ms,
        "end_ms": end_ms,
        "formatted_range": formatted_range,
        "lens_id": row["lens_id"],
        "lens_key": row["lens_key"],
        "kind": row["kind"],
        "support_kind": row["support_kind"],
        "relevance": int(row["relevance"]) if row["relevance"] is not None else None,
        "transcript_method": row["transcript_method"],
    }


def _load_first_evidence_meta(
    conn: sqlite3.Connection,
    insight_ids: list[str],
) -> dict[str, dict[str, Any]]:
    if not insight_ids:
        return {}
    placeholders = ",".join("?" for _ in insight_ids)
    rows = conn.execute(
        f"""
        SELECT
            e.insight_id,
            e.segment_id,
            s.start_ms,
            s.end_ms,
            e.position
        FROM evidence e
        JOIN segments s ON s.id = e.segment_id
        WHERE e.insight_id IN ({placeholders})
        ORDER BY e.insight_id ASC, e.position ASC, s.start_ms ASC
        """,
        insight_ids,
    ).fetchall()
    meta: dict[str, dict[str, Any]] = {}
    for row in rows:
        ins_id = str(row["insight_id"])
        if ins_id not in meta:
            meta[ins_id] = {
                "segment_id": str(row["segment_id"]),
                "start_ms": int(row["start_ms"]),
                "end_ms": int(row["end_ms"]),
            }
    return meta


def _retrieve_like_candidates(
    conn: sqlite3.Connection,
    query: str,
    *,
    scope_source_ids: list[str] | None,
    lens_id: str | None,
    language: str | None,
    kind: str | None,
    entity_type: str | None,
    limit: int = TOP_K_PER_CHANNEL,
) -> list[dict[str, Any]]:
    """Fallback controlado por substring `LIKE` preservando símbolos (C++, C#, pytest -q, >=)."""
    cleaned = _strip_outer_balanced_quotes(query).lower()
    if not cleaned:
        return []

    base_clauses, base_params = _build_scope_clauses(
        alias_source_id="f.source_id",
        alias_entity_type="f.entity_type",
        scope_source_ids=scope_source_ids,
        lens_id=lens_id,
        language=language,
        kind=kind,
        entity_type=entity_type,
    )

    # Tenta frase exata primeiro (ex.: "pytest -q", "C++", ">= 3.12")
    exact_pattern = f"%{_escape_like(cleaned)}%"
    exact_sql = f"""
        SELECT
            f.entity_type,
            f.entity_id,
            f.source_id,
            f.title,
            f.body,
            src.title AS source_title,
            src.language AS source_language,
            seg.start_ms,
            seg.end_ms,
            hl.segment_id AS highlight_segment_id,
            hl.start_ms AS highlight_start_ms,
            hl.end_ms AS highlight_end_ms,
            tr.method AS transcript_method,
            r.lens_id,
            l.key AS lens_key,
            ins.kind,
            ins.support_kind,
            ins.relevance,
            CASE
                WHEN LOWER(f.title) LIKE ? ESCAPE '\\' THEN 2.0
                ELSE 1.0
            END AS raw_score
        {_ENRICHED_FROM_FTS}
        WHERE {" AND ".join(base_clauses)}
          AND (LOWER(f.title) LIKE ? ESCAPE '\\' OR LOWER(f.body) LIKE ? ESCAPE '\\')
        ORDER BY raw_score DESC, LENGTH(f.body) ASC, f.entity_id ASC
        LIMIT ?
    """
    rows = conn.execute(
        exact_sql,
        [exact_pattern, *base_params, exact_pattern, exact_pattern, limit],
    ).fetchall()

    # Se não encontrou frase contígua e há múltiplos termos (ou pontuação externa), exige AND.
    if not rows:
        parts = [p.strip("?!.,;:()\"'") for p in cleaned.split()]
        parts = [p for p in parts if p]
        if len(parts) > 1 or (len(parts) == 1 and parts[0] != cleaned):
            term_clauses: list[str] = []
            term_params: list[Any] = []
            for part in parts:
                pat = f"%{_escape_like(part)}%"
                term_clauses.append(
                    "(LOWER(f.title) LIKE ? ESCAPE '\\' OR LOWER(f.body) LIKE ? ESCAPE '\\')"
                )
                term_params.extend([pat, pat])
            and_sql = f"""
                SELECT
                    f.entity_type,
                    f.entity_id,
                    f.source_id,
                    f.title,
                    f.body,
                    src.title AS source_title,
                    src.language AS source_language,
                    seg.start_ms,
                    seg.end_ms,
                    hl.segment_id AS highlight_segment_id,
                    hl.start_ms AS highlight_start_ms,
                    hl.end_ms AS highlight_end_ms,
                    tr.method AS transcript_method,
                    r.lens_id,
                    l.key AS lens_key,
                    ins.kind,
                    ins.support_kind,
                    ins.relevance,
                    1.0 AS raw_score
                {_ENRICHED_FROM_FTS}
                WHERE {" AND ".join(base_clauses)}
                  AND {" AND ".join(term_clauses)}
                ORDER BY LENGTH(f.body) ASC, f.entity_id ASC
                LIMIT ?
            """
            rows = conn.execute(and_sql, [*base_params, *term_params, limit]).fetchall()

    insight_ids = [str(row["entity_id"]) for row in rows if row["entity_type"] == "insight"]
    ev_meta = _load_first_evidence_meta(conn, insight_ids)

    hits: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    for row in rows:
        key = (str(row["entity_type"]), str(row["entity_id"]))
        if key in seen:
            continue
        seen.add(key)
        hit = _format_hit_from_row(row, query=query, evidence_meta=ev_meta)
        hit["bm25_score"] = float(row["raw_score"])
        hit["score"] = float(row["raw_score"])
        hits.append(hit)
    return hits


def _retrieve_lexical_candidates(
    conn: sqlite3.Connection,
    query: str,
    *,
    scope_source_ids: list[str] | None,
    lens_id: str | None,
    language: str | None,
    kind: str | None,
    entity_type: str | None,
    limit: int = TOP_K_PER_CHANNEL,
) -> list[dict[str, Any]]:
    if _needs_symbol_fallback(query):
        return _retrieve_like_candidates(
            conn,
            query,
            scope_source_ids=scope_source_ids,
            lens_id=lens_id,
            language=language,
            kind=kind,
            entity_type=entity_type,
            limit=limit,
        )

    fts_query = _build_safe_fts_query(query)
    if not fts_query:
        return _retrieve_like_candidates(
            conn,
            query,
            scope_source_ids=scope_source_ids,
            lens_id=lens_id,
            language=language,
            kind=kind,
            entity_type=entity_type,
            limit=limit,
        )

    clauses, scope_params = _build_scope_clauses(
        alias_source_id="f.source_id",
        alias_entity_type="f.entity_type",
        scope_source_ids=scope_source_ids,
        lens_id=lens_id,
        language=language,
        kind=kind,
        entity_type=entity_type,
    )
    sql = f"""
        SELECT
            f.entity_type,
            f.entity_id,
            f.source_id,
            f.title,
            f.body,
            src.title AS source_title,
            src.language AS source_language,
            seg.start_ms,
            seg.end_ms,
            hl.segment_id AS highlight_segment_id,
            hl.start_ms AS highlight_start_ms,
            hl.end_ms AS highlight_end_ms,
            tr.method AS transcript_method,
            r.lens_id,
            l.key AS lens_key,
            ins.kind,
            ins.support_kind,
            ins.relevance,
            bm25(search_fts) AS bm25_rank
        {_ENRICHED_FROM_FTS}
        WHERE search_fts MATCH ?
          AND {" AND ".join(clauses)}
        ORDER BY bm25_rank ASC, f.entity_id ASC
        LIMIT ?
    """
    try:
        rows = conn.execute(sql, [fts_query, *scope_params, limit]).fetchall()
    except sqlite3.OperationalError:
        return _retrieve_like_candidates(
            conn,
            query,
            scope_source_ids=scope_source_ids,
            lens_id=lens_id,
            language=language,
            kind=kind,
            entity_type=entity_type,
            limit=limit,
        )

    insight_ids = [str(row["entity_id"]) for row in rows if row["entity_type"] == "insight"]
    ev_meta = _load_first_evidence_meta(conn, insight_ids)

    hits: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    for row in rows:
        key = (str(row["entity_type"]), str(row["entity_id"]))
        if key in seen:
            continue
        seen.add(key)
        hit = _format_hit_from_row(row, query=query, evidence_meta=ev_meta)
        # SQLite FTS5 bm25() retorna valores negativos (mais negativo = mais relevante)
        bm25_val = float(row["bm25_rank"])
        positive_score = round(-bm25_val, 6) if bm25_val < 0 else round(bm25_val, 6)
        hit["bm25_score"] = positive_score
        hit["score"] = positive_score
        hits.append(hit)
    return hits


class _VectorCandidateHeapItem:
    """Wrapper para min-heap de tamanho K preservando desempate (-sim, entity_type, entity_id)."""

    __slots__ = ("sim", "entity_type", "entity_id")

    def __init__(self, sim: float, entity_type: str, entity_id: str) -> None:
        self.sim = sim
        self.entity_type = entity_type
        self.entity_id = entity_id

    def __lt__(self, other: _VectorCandidateHeapItem) -> bool:
        # Pior candidato fica no topo da min-heap (menor sim; ou maior entity_type/entity_id).
        if self.sim != other.sim:
            return self.sim < other.sim
        if self.entity_type != other.entity_type:
            return self.entity_type > other.entity_type
        return self.entity_id > other.entity_id


def _score_blob_batch(
    batch: list[tuple[str, str, bytes, float | None]],
    *,
    target_dim: int,
    query_unit: array[float] | None,
    query_np: Any,
    top_heap: list[_VectorCandidateHeapItem],
    heap_limit: int,
) -> None:
    if not batch:
        return
    if query_unit is None:
        for ent_type, ent_id, _, _ in batch:
            cand = _VectorCandidateHeapItem(0.0, ent_type, ent_id)
            if len(top_heap) < heap_limit:
                heapq.heappush(top_heap, cand)
            elif top_heap[0] < cand:
                heapq.heapreplace(top_heap, cand)
        return

    if _np is not None and query_np is not None:
        buf = b"".join(item[2] for item in batch)
        mat = _np.frombuffer(buf, dtype="<f4").reshape(len(batch), target_dim)
        sims = mat @ query_np
        for (ent_type, ent_id, _, row_norm), sim_val in zip(batch, sims.tolist(), strict=True):
            sim = 0.0 if (row_norm is not None and float(row_norm) == 0.0) else float(sim_val)
            cand = _VectorCandidateHeapItem(sim, ent_type, ent_id)
            if len(top_heap) < heap_limit:
                heapq.heappush(top_heap, cand)
            elif top_heap[0] < cand:
                heapq.heapreplace(top_heap, cand)
        return

    for ent_type, ent_id, raw_blob, row_norm in batch:
        if row_norm is not None and float(row_norm) == 0.0:
            sim = 0.0
        else:
            sim = _dot_product(query_unit, _decode_float32_blob(raw_blob))
        cand = _VectorCandidateHeapItem(sim, ent_type, ent_id)
        if len(top_heap) < heap_limit:
            heapq.heappush(top_heap, cand)
        elif top_heap[0] < cand:
            heapq.heapreplace(top_heap, cand)


def _retrieve_vector_candidates(
    conn: sqlite3.Connection,
    query: str,
    *,
    embedding_model_id: str,
    query_vector: list[float],
    scope_source_ids: list[str] | None,
    lens_id: str | None,
    language: str | None,
    kind: str | None,
    entity_type: str | None,
    limit: int = TOP_K_PER_CHANNEL,
) -> list[dict[str, Any]]:
    """Recupera top-K por cosine similarity isolado estritamente por `model_id` (§7).

    Executa busca em dois estágios:
    1. Varredura em passo único sobre `embeddings` (índice `(model_id, dimension, source_id)`),
       sem join de 7 tabelas, filtrando escopos ativos e pontuando blobs `float32` em lote
       (com `numpy` opcional ou fallback `math.sumprod`, mais fallback `vector_ref` JSON legado).
    2. Hidratação e validação final de metadados apenas para os vencedores do top-K.
    """
    target_dim = len(query_vector)
    if target_dim == 0 or limit <= 0:
        return []

    # 1. Resolver conjunto de fontes ativas elegíveis uma única vez por consulta.
    clean_lang = language.strip().lower() if isinstance(language, str) and language.strip() else ""
    if clean_lang:
        active_rows = conn.execute(
            """
            SELECT id
            FROM sources
            WHERE deleted_at IS NULL
              AND (LOWER(language) = ? OR LOWER(language) LIKE ? ESCAPE '\\')
            """,
            (clean_lang, f"{_escape_like(clean_lang)}-%"),
        ).fetchall()
    else:
        active_rows = conn.execute("SELECT id FROM sources WHERE deleted_at IS NULL").fetchall()
    active_source_ids = {str(r["id"]) for r in active_rows}

    if scope_source_ids is not None:
        eligible_source_ids = active_source_ids.intersection(scope_source_ids)
    else:
        eligible_source_ids = active_source_ids

    if not eligible_source_ids:
        return []

    query_blob, query_norm = _encode_normalized_vector(query_vector)
    query_unit = _decode_float32_blob(query_blob) if query_norm > 0.0 else None
    query_np = (
        _np.frombuffer(query_blob, dtype="<f4").copy()
        if (_np is not None and query_unit is not None)
        else None
    )

    stage1_clauses: list[str] = ["e.model_id = ?", "e.dimension = ?"]
    stage1_params: list[Any] = [embedding_model_id, target_dim]
    stage1_joins = ""

    filter_in_python = True
    if scope_source_ids is not None and len(eligible_source_ids) <= SQLITE_IN_CHUNK_SIZE:
        ordered_ids = sorted(eligible_source_ids)
        placeholders = ",".join("?" for _ in ordered_ids)
        stage1_clauses.append(f"e.source_id IN ({placeholders})")
        stage1_params.extend(ordered_ids)
        filter_in_python = False

    if entity_type is not None:
        stage1_clauses.append("e.entity_type = ?")
        stage1_params.append(entity_type)

    needs_insight_join = lens_id is not None or kind is not None
    if needs_insight_join:
        stage1_joins = (
            "JOIN insights ins ON e.entity_type = 'insight' AND ins.id = e.entity_id "
            "JOIN runs r ON r.id = ins.run_id "
            "JOIN lenses l ON l.id = r.lens_id"
        )
        stage1_clauses.append("ins.status = 'valid'")
        if lens_id is not None:
            clean_lens = lens_id.strip()
            stage1_clauses.append("(r.lens_id = ? OR l.key = ?)")
            stage1_params.extend([clean_lens, clean_lens])
        if kind is not None:
            stage1_clauses.append("ins.kind = ?")
            stage1_params.append(kind)

    rejected_insight_ids: set[str] = set()
    if not needs_insight_join and entity_type in (None, "insight"):
        rej_rows = conn.execute("SELECT id FROM insights WHERE status != 'valid'").fetchall()
        rejected_insight_ids = {str(r["id"]) for r in rej_rows}

    stage1_sql = f"""
        SELECT
            e.entity_type,
            e.entity_id,
            e.source_id,
            e.vector_blob,
            e.vector_norm,
            e.vector_ref
        FROM embeddings e
        {stage1_joins}
        WHERE {" AND ".join(stage1_clauses)}
    """

    expected_blob_len = target_dim * 4
    heap_limit = max(limit, min(limit * 2, limit + 50))
    top_heap: list[_VectorCandidateHeapItem] = []
    blob_batch: list[tuple[str, str, bytes, float | None]] = []

    cursor = conn.execute(stage1_sql, stage1_params)
    try:
        for row in cursor:
            ent_type = str(row["entity_type"])
            ent_id = str(row["entity_id"])
            row_source_id = row["source_id"]

            if row_source_id is not None:
                if filter_in_python and str(row_source_id) not in eligible_source_ids:
                    continue
            else:
                # Fallback para linhas legadas sem source_id preenchido.
                resolved_sid = _resolve_entity_source_id(conn, ent_type, ent_id)
                if resolved_sid is None or resolved_sid not in eligible_source_ids:
                    continue

            if ent_type == "insight" and rejected_insight_ids and ent_id in rejected_insight_ids:
                continue

            raw_blob = row["vector_blob"]
            if raw_blob is not None and len(raw_blob) == expected_blob_len:
                blob_bytes = bytes(raw_blob) if not isinstance(raw_blob, bytes) else raw_blob
                row_norm_raw = row["vector_norm"]
                row_norm = float(row_norm_raw) if row_norm_raw is not None else None
                blob_batch.append((ent_type, ent_id, blob_bytes, row_norm))
                if len(blob_batch) >= _SCORE_BATCH_SIZE:
                    _score_blob_batch(
                        blob_batch,
                        target_dim=target_dim,
                        query_unit=query_unit,
                        query_np=query_np,
                        top_heap=top_heap,
                        heap_limit=heap_limit,
                    )
                    blob_batch.clear()
            else:
                try:
                    vec = json.loads(str(row["vector_ref"]))
                    if not isinstance(vec, list) or len(vec) != target_dim:
                        continue
                    fvec = [float(v) for v in vec]
                except (ValueError, TypeError):
                    continue
                sim = _cosine_similarity(query_vector, fvec)
                cand = _VectorCandidateHeapItem(sim, ent_type, ent_id)
                if len(top_heap) < heap_limit:
                    heapq.heappush(top_heap, cand)
                elif top_heap[0] < cand:
                    heapq.heapreplace(top_heap, cand)

        if blob_batch:
            _score_blob_batch(
                blob_batch,
                target_dim=target_dim,
                query_unit=query_unit,
                query_np=query_np,
                top_heap=top_heap,
                heap_limit=heap_limit,
            )
            blob_batch.clear()
    finally:
        cursor.close()

    if not top_heap:
        return []

    top_candidates = sorted(
        top_heap,
        key=lambda item: (-item.sim, item.entity_type, item.entity_id),
    )

    pair_clauses = " OR ".join("(e.entity_type = ? AND e.entity_id = ?)" for _ in top_candidates)
    pair_params: list[Any] = [embedding_model_id]
    for cand in top_candidates:
        pair_params.extend([cand.entity_type, cand.entity_id])

    stage2_sql = f"""
        SELECT
            e.entity_type,
            e.entity_id,
            COALESCE(tr.source_id, r.source_id, hl.source_id, src_direct.id) AS source_id,
            src.title AS source_title,
            src.language AS source_language,
            COALESCE(ins.title, hl.quote, src_direct.title, src.title) AS title,
            COALESCE(seg.text, ins.claim, hl.note, hl.quote, src_direct.title, '') AS body,
            seg.start_ms,
            seg.end_ms,
            hl.segment_id AS highlight_segment_id,
            hl.start_ms AS highlight_start_ms,
            hl.end_ms AS highlight_end_ms,
            tr.method AS transcript_method,
            r.lens_id,
            l.key AS lens_key,
            ins.kind,
            ins.support_kind,
            ins.relevance
        FROM embeddings e
        LEFT JOIN segments seg ON e.entity_type = 'segment' AND seg.id = e.entity_id
        LEFT JOIN transcripts tr ON tr.id = seg.transcript_id
        LEFT JOIN insights ins ON e.entity_type = 'insight' AND ins.id = e.entity_id
        LEFT JOIN runs r ON r.id = ins.run_id
        LEFT JOIN lenses l ON l.id = r.lens_id
        LEFT JOIN transcript_highlights hl ON e.entity_type = 'highlight' AND hl.id = e.entity_id
        LEFT JOIN sources src_direct ON e.entity_type = 'source' AND src_direct.id = e.entity_id
        JOIN sources src
          ON src.id = COALESCE(tr.source_id, r.source_id, hl.source_id, src_direct.id)
        WHERE e.model_id = ?
          AND src.deleted_at IS NULL
          AND (e.entity_type != 'insight' OR (ins.id IS NOT NULL AND ins.status = 'valid'))
          AND (e.entity_type != 'highlight' OR hl.id IS NOT NULL)
          AND ({pair_clauses})
    """
    hydrated_rows = conn.execute(stage2_sql, pair_params).fetchall()
    rows_by_key: dict[tuple[str, str], sqlite3.Row] = {
        (str(r["entity_type"]), str(r["entity_id"])): r for r in hydrated_rows
    }

    valid_candidates: list[_VectorCandidateHeapItem] = []
    seen_keys: set[tuple[str, str]] = set()
    for cand in top_candidates:
        key = (cand.entity_type, cand.entity_id)
        if key in seen_keys or key not in rows_by_key:
            continue
        seen_keys.add(key)
        valid_candidates.append(cand)
        if len(valid_candidates) >= limit:
            break

    insight_ids = [cand.entity_id for cand in valid_candidates if cand.entity_type == "insight"]
    ev_meta = _load_first_evidence_meta(conn, insight_ids)

    hits: list[dict[str, Any]] = []
    for cand in valid_candidates:
        row = rows_by_key[(cand.entity_type, cand.entity_id)]
        hit = _format_hit_from_row(row, query=query, evidence_meta=ev_meta)
        hit["vector_similarity"] = round(cand.sim, 6)
        hit["score"] = round(cand.sim, 6)
        hits.append(hit)
    return hits


def _fuse_rrf(
    lexical_hits: list[dict[str, Any]],
    vector_hits: list[dict[str, Any]],
    *,
    k: int = RRF_K,
) -> list[dict[str, Any]]:
    """Combina listas lexical e vetorial via Reciprocal Rank Fusion deduplicado."""
    fused: dict[tuple[str, str], dict[str, Any]] = {}

    for rank, hit in enumerate(lexical_hits, start=1):
        key = (hit["entity_type"], hit["entity_id"])
        entry = fused.setdefault(key, dict(hit))
        entry["lexical_rank"] = rank
        entry["rrf_score"] = entry.get("rrf_score", 0.0) + (1.0 / (k + rank))

    for rank, hit in enumerate(vector_hits, start=1):
        key = (hit["entity_type"], hit["entity_id"])
        if key not in fused:
            fused[key] = dict(hit)
        entry = fused[key]
        entry["vector_rank"] = rank
        entry["vector_similarity"] = hit.get("vector_similarity")
        entry["rrf_score"] = entry.get("rrf_score", 0.0) + (1.0 / (k + rank))

    results = list(fused.values())
    for item in results:
        rrf_val = round(float(item["rrf_score"]), 8)
        item["rrf_score"] = rrf_val
        item["score"] = rrf_val

    results.sort(
        key=lambda item: (
            -item["rrf_score"],
            min(item.get("lexical_rank") or 10_000, item.get("vector_rank") or 10_000),
            item["entity_type"],
            item["entity_id"],
        )
    )
    return results


def search_library(
    db: Database,
    query: str,
    *,
    scope_source_ids: list[str] | None = None,
    collection_id: str | None = None,
    tag_ids: list[str] | None = None,
    lens_id: str | None = None,
    language: str | None = None,
    kind: str | None = None,
    entity_type: str | None = None,
    limit: int = 20,
    vector_enabled: bool = False,
    embedding_model_id: str | None = None,
    query_vector: list[float] | None = None,
) -> dict[str, Any]:
    """Executa busca lexical FTS5 (com símbolos) e RRF vetorial opcional com fallback."""
    if (
        isinstance(limit, bool)
        or not isinstance(limit, int)
        or not (1 <= limit <= MAX_SEARCH_LIMIT)
    ):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"O parâmetro limit deve estar entre 1 e {MAX_SEARCH_LIMIT}.",
            status_code=422,
        )

    clean_query = (query or "").strip()
    if not clean_query:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "A consulta de busca não pode ser vazia.",
            status_code=422,
        )

    warnings: list[str] = []

    with db.connect() as conn:
        effective_scope_ids, _ = resolve_group_scope(
            conn,
            scope_source_ids=scope_source_ids,
            collection_id=collection_id,
            tag_ids=tag_ids,
        )

        if effective_scope_ids is not None and len(effective_scope_ids) == 0:
            search_mode = "lexical"
            if vector_enabled:
                search_mode = "lexical_fallback"
                warnings.append(
                    "Busca vetorial ignorada porque o escopo informado está vazio; "
                    "usando fallback lexical."
                )
            return {
                "query": clean_query,
                "search_mode": search_mode,
                "total": 0,
                "hits": [],
                "warnings": warnings,
            }

        if effective_scope_ids is not None and len(effective_scope_ids) > SQLITE_IN_CHUNK_SIZE:
            merged_lex: dict[tuple[str, str], dict[str, Any]] = {}
            for scope_chunk in chunked(effective_scope_ids, SQLITE_IN_CHUNK_SIZE):
                chunk_hits = _retrieve_lexical_candidates(
                    conn,
                    clean_query,
                    scope_source_ids=scope_chunk,
                    lens_id=lens_id,
                    language=language,
                    kind=kind,
                    entity_type=entity_type,
                    limit=TOP_K_PER_CHANNEL,
                )
                for h in chunk_hits:
                    key = (str(h["entity_type"]), str(h["entity_id"]))
                    prev = merged_lex.get(key)
                    if prev is None or float(h["score"]) > float(prev["score"]):
                        merged_lex[key] = h
            lexical_hits = sorted(
                merged_lex.values(),
                key=lambda item: (-float(item["score"]), str(item["entity_id"])),
            )[:TOP_K_PER_CHANNEL]
        else:
            lexical_hits = _retrieve_lexical_candidates(
                conn,
                clean_query,
                scope_source_ids=effective_scope_ids,
                lens_id=lens_id,
                language=language,
                kind=kind,
                entity_type=entity_type,
                limit=TOP_K_PER_CHANNEL,
            )

        if not vector_enabled:
            final_hits = lexical_hits[:limit]
            return {
                "query": clean_query,
                "search_mode": "lexical",
                "total": len(final_hits),
                "hits": final_hits,
                "warnings": warnings,
            }

        clean_model_id = (embedding_model_id or "").strip()
        if not clean_model_id or query_vector is None:
            warnings.append(
                "Busca vetorial indisponível (embedding_model_id ou query_vector ausente); "
                "usando fallback lexical FTS5."
            )
            final_hits = lexical_hits[:limit]
            return {
                "query": clean_query,
                "search_mode": "lexical_fallback",
                "total": len(final_hits),
                "hits": final_hits,
                "warnings": warnings,
            }

        validated_query_vec = _validate_vector(query_vector, field_name="query_vector")
        vector_hits = _retrieve_vector_candidates(
            conn,
            clean_query,
            embedding_model_id=clean_model_id,
            query_vector=validated_query_vec,
            scope_source_ids=effective_scope_ids,
            lens_id=lens_id,
            language=language,
            kind=kind,
            entity_type=entity_type,
            limit=TOP_K_PER_CHANNEL,
        )

    if not vector_hits:
        warnings.append(
            f"Nenhum embedding encontrado para o modelo '{clean_model_id}' no escopo informado; "
            "usando fallback lexical FTS5."
        )
        final_hits = lexical_hits[:limit]
        return {
            "query": clean_query,
            "search_mode": "lexical_fallback",
            "total": len(final_hits),
            "hits": final_hits,
            "warnings": warnings,
        }

    fused_hits = _fuse_rrf(lexical_hits, vector_hits, k=RRF_K)[:limit]
    return {
        "query": clean_query,
        "search_mode": "hybrid",
        "embedding_model_id": clean_model_id,
        "total": len(fused_hits),
        "hits": fused_hits,
        "warnings": warnings,
    }


def purge_deleted_source(
    db: Database,
    blobs: BlobStore,
    source_id: str,
    *,
    exports_dir: Path | None = None,
) -> dict[str, Any]:
    """Executa exclusão lógica imediata e purge seguro de FTS, vetores, destaques e exports."""
    deleted_at = utc_now_iso()
    media_checks: list[tuple[str, int]] = []
    export_safe_paths: list[str] = []
    fts_removed = 0
    embeddings_removed = 0
    highlights_removed = 0
    exports_removed = 0

    with db.connect() as conn:
        source_row = conn.execute(
            "SELECT id, deleted_at FROM sources WHERE id = ?",
            (source_id,),
        ).fetchone()
        if source_row is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )

        conn.execute(
            "UPDATE sources SET deleted_at = COALESCE(deleted_at, ?) WHERE id = ?",
            (deleted_at, source_id),
        )

        segment_ids = [
            str(row["id"])
            for row in conn.execute(
                """
                SELECT s.id
                FROM segments s
                JOIN transcripts t ON t.id = s.transcript_id
                WHERE t.source_id = ?
                """,
                (source_id,),
            ).fetchall()
        ]
        insight_ids = [
            str(row["id"])
            for row in conn.execute(
                """
                SELECT i.id
                FROM insights i
                JOIN runs r ON r.id = i.run_id
                WHERE r.source_id = ?
                """,
                (source_id,),
            ).fetchall()
        ]

        highlight_ids = [
            str(row["id"])
            for row in conn.execute(
                "SELECT id FROM transcript_highlights WHERE source_id = ?",
                (source_id,),
            ).fetchall()
        ]

        cur_fts = conn.execute(
            "DELETE FROM search_fts WHERE source_id = ?",
            (source_id,),
        )
        fts_removed = max(0, cur_fts.rowcount)

        cur_emb_direct = conn.execute(
            "DELETE FROM embeddings WHERE source_id = ?",
            (source_id,),
        )
        embeddings_removed += max(0, cur_emb_direct.rowcount)

        if highlight_ids:
            for id_chunk in chunked(highlight_ids):
                placeholders = ",".join("?" for _ in id_chunk)
                cur_emb_hl = conn.execute(
                    "DELETE FROM embeddings "
                    "WHERE source_id IS NULL "
                    f"AND entity_type = 'highlight' AND entity_id IN ({placeholders})",
                    id_chunk,
                )
                embeddings_removed += max(0, cur_emb_hl.rowcount)

        cur_hl = conn.execute(
            "DELETE FROM transcript_highlights WHERE source_id = ?",
            (source_id,),
        )
        highlights_removed = max(0, cur_hl.rowcount)

        export_rows = conn.execute(
            """
            SELECT DISTINCT e.id, e.safe_path
            FROM exports e
            LEFT JOIN export_sources es ON es.export_id = e.id
            WHERE e.source_id = ? OR es.source_id = ?
            """,
            (source_id, source_id),
        ).fetchall()
        export_ids = [str(row["id"]) for row in export_rows]
        export_safe_paths = [str(row["safe_path"]) for row in export_rows if row["safe_path"]]
        if export_ids:
            for id_chunk in chunked(export_ids):
                placeholders = ",".join("?" for _ in id_chunk)
                cur_exp = conn.execute(
                    f"DELETE FROM exports WHERE id IN ({placeholders})",
                    id_chunk,
                )
                exports_removed += max(0, cur_exp.rowcount)

        conn.execute(
            "DELETE FROM collection_sources WHERE source_id = ?",
            (source_id,),
        )
        conn.execute(
            "DELETE FROM source_tags WHERE source_id = ?",
            (source_id,),
        )

        cur_emb_src = conn.execute(
            "DELETE FROM embeddings "
            "WHERE source_id IS NULL AND entity_type = 'source' AND entity_id = ?",
            (source_id,),
        )
        embeddings_removed += max(0, cur_emb_src.rowcount)

        if segment_ids:
            for id_chunk in chunked(segment_ids):
                placeholders = ",".join("?" for _ in id_chunk)
                cur_emb_seg = conn.execute(
                    "DELETE FROM embeddings "
                    "WHERE source_id IS NULL "
                    f"AND entity_type = 'segment' AND entity_id IN ({placeholders})",
                    id_chunk,
                )
                embeddings_removed += max(0, cur_emb_seg.rowcount)

        if insight_ids:
            for id_chunk in chunked(insight_ids):
                placeholders = ",".join("?" for _ in id_chunk)
                cur_emb_ins = conn.execute(
                    "DELETE FROM embeddings "
                    "WHERE source_id IS NULL "
                    f"AND entity_type = 'insight' AND entity_id IN ({placeholders})",
                    id_chunk,
                )
                embeddings_removed += max(0, cur_emb_ins.rowcount)

        media_rows = conn.execute(
            """
            SELECT DISTINCT sha256, safe_relative_path
            FROM media_assets
            WHERE source_id = ?
            """,
            (source_id,),
        ).fetchall()

        for media_row in media_rows:
            sha256 = str(media_row["sha256"])
            rel_path = str(media_row["safe_relative_path"])
            ref_row = conn.execute(
                """
                SELECT COUNT(*) AS cnt
                FROM media_assets ma
                JOIN sources s ON s.id = ma.source_id
                WHERE ma.sha256 = ? AND s.deleted_at IS NULL AND s.id != ?
                """,
                (sha256, source_id),
            ).fetchone()
            active_refs = int(ref_row["cnt"]) if ref_row is not None else 0
            media_checks.append((rel_path, active_refs))

    blobs_deleted = 0
    blobs_retained_shared = 0
    blobs_deferred_delete = 0
    for rel_path, active_refs in media_checks:
        try:
            if blobs.delete_if_unreferenced(rel_path, ref_count=active_refs):
                blobs_deleted += 1
            elif active_refs > 0:
                blobs_retained_shared += 1
        except (PermissionError, OSError):
            blobs_deferred_delete += 1

    exports_files_deleted = 0
    exports_deferred_delete = 0
    if exports_dir is not None and export_safe_paths:
        resolved_exports_root = Path(exports_dir).resolve()
        for safe_path in export_safe_paths:
            if (
                not safe_path
                or ".." in safe_path
                or "/" in safe_path
                or "\\" in safe_path
                or ":" in safe_path
            ):
                continue
            target_file = (resolved_exports_root / safe_path).resolve()
            if target_file.parent != resolved_exports_root:
                continue
            try:
                if target_file.is_file():
                    target_file.unlink()
                    exports_files_deleted += 1
            except (PermissionError, OSError):
                exports_deferred_delete += 1
            meta_file = (resolved_exports_root / f"{safe_path}.meta.json").resolve()
            if meta_file.parent == resolved_exports_root:
                try:
                    if meta_file.is_file():
                        meta_file.unlink()
                except (PermissionError, OSError):
                    exports_deferred_delete += 1

    return {
        "source_id": source_id,
        "deleted": True,
        "fts_removed": fts_removed,
        "embeddings_removed": embeddings_removed,
        "highlights_removed": highlights_removed,
        "exports_removed": exports_removed,
        "exports_files_deleted": exports_files_deleted,
        "exports_deferred_delete": exports_deferred_delete,
        "blobs_deleted": blobs_deleted,
        "blobs_retained_shared": blobs_retained_shared,
        "blobs_deferred_delete": blobs_deferred_delete,
    }
