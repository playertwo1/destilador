"""Rotas FastAPI de insights, evidências resolvidas e mapa de relevância (§8, §9)."""

from __future__ import annotations

import json
from typing import Any

from fastapi import APIRouter, Depends, Query

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.proof import derive_precision, format_ms_range, has_word_times
from packages.storage.db import Database, chunked

RELEVANCE_WINDOW_MS = 60_000
RELEVANCE_SEGMENT_BUCKET_SIZE = 10
NON_TIMED_SOURCE_KINDS = frozenset({"document", "article"})


def _is_timed_source_kind(source_kind: str | None) -> bool:
    return (source_kind or "").strip().lower() not in NON_TIMED_SOURCE_KINDS


_INSIGHT_SELECT_SQL = """
    SELECT
        i.id,
        i.run_id,
        i.title,
        i.claim,
        i.kind,
        i.support_kind,
        i.relevance,
        i.action_json,
        i.status,
        i.created_at,
        r.source_id,
        r.transcript_id,
        r.lens_id,
        r.lens_version,
        r.provider,
        r.model,
        r.prompt_hash,
        l.key AS lens_key,
        l.title AS lens_title
    FROM insights i
    JOIN runs r ON r.id = i.run_id
    JOIN lenses l ON l.id = r.lens_id
"""


def _parse_action_json(raw_json: str | None) -> Any:
    if not raw_json:
        return None
    try:
        return json.loads(raw_json)
    except json.JSONDecodeError:
        return None


def _build_evidence_item(row: Any, *, is_timed: bool = True) -> dict[str, Any]:
    start_ms = int(row["start_ms"])
    end_ms = int(row["end_ms"])
    segment_ordinal = int(row["segment_ordinal"])
    precision = derive_precision(
        str(row["transcript_method"]),
        has_word_times(row["word_times_json"]),
    )
    quote = row["quote"] if row["quote"] else str(row["segment_text"]).strip()
    formatted_range = (
        format_ms_range(start_ms, end_ms) if is_timed else f"Trecho {segment_ordinal + 1}"
    )
    return {
        "segment_id": row["segment_id"],
        "segment_ordinal": segment_ordinal,
        "source_id": row["source_id"],
        "start_ms": start_ms,
        "end_ms": end_ms,
        "timestamp_precision": str(precision),
        "quote": quote,
        "formatted_range": formatted_range,
        "position": int(row["position"]),
    }


def _fetch_evidence_by_insight(
    conn: Any,
    insight_ids: list[str],
    *,
    is_timed: bool = True,
) -> dict[str, list[dict[str, Any]]]:
    evidence_by_insight: dict[str, list[dict[str, Any]]] = {ins_id: [] for ins_id in insight_ids}
    if not insight_ids:
        return evidence_by_insight

    for id_chunk in chunked(insight_ids):
        placeholders = ",".join("?" for _ in id_chunk)
        ev_rows = conn.execute(
            f"""
            SELECT
                e.insight_id,
                e.segment_id,
                e.quote,
                e.position,
                s.ordinal AS segment_ordinal,
                s.start_ms,
                s.end_ms,
                s.text AS segment_text,
                s.word_times_json,
                t.source_id,
                t.method AS transcript_method
            FROM evidence e
            JOIN segments s ON s.id = e.segment_id
            JOIN transcripts t ON t.id = s.transcript_id
            WHERE e.insight_id IN ({placeholders})
            ORDER BY e.position ASC, s.start_ms ASC
            """,
            id_chunk,
        ).fetchall()
        for ev_row in ev_rows:
            evidence_by_insight[ev_row["insight_id"]].append(
                _build_evidence_item(ev_row, is_timed=is_timed)
            )
    return evidence_by_insight


def _build_insight_item(
    row: Any,
    evidence: list[dict[str, Any]],
    *,
    include_prompt_hash: bool = False,
    notes: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {
        "id": row["id"],
        "run_id": row["run_id"],
        "source_id": row["source_id"],
        "transcript_id": row["transcript_id"],
        "lens_id": row["lens_id"],
        "lens_key": row["lens_key"],
        "lens_title": row["lens_title"],
        "lens_version": row["lens_version"],
        "provider": row["provider"],
        "model": row["model"],
        "title": row["title"],
        "claim": row["claim"],
        "kind": row["kind"],
        "type": row["kind"],
        "support_kind": row["support_kind"],
        "relevance": int(row["relevance"]),
        "action": _parse_action_json(row["action_json"]),
        "status": row["status"],
        "created_at": row["created_at"],
        "evidence": evidence,
    }
    if include_prompt_hash:
        item["prompt_hash"] = row["prompt_hash"]
    if notes is not None:
        item["notes"] = notes
    return item


def _build_relevance_map(
    items: list[dict[str, Any]],
    *,
    is_timed: bool = True,
) -> list[dict[str, Any]]:
    """Agrega relevância em janelas de 60s (mídia) ou faixas de trechos (texto)."""
    buckets: dict[int, dict[str, Any]] = {}
    for item in items:
        if item.get("status") != "valid":
            continue
        relevance = int(item.get("relevance", 0))
        seen_windows: set[int] = set()
        for ev in item.get("evidence", []):
            start_ms = int(ev["start_ms"])
            end_ms = int(ev.get("end_ms", start_ms))
            if is_timed:
                window_idx = start_ms // RELEVANCE_WINDOW_MS
            else:
                segment_ordinal = max(0, int(ev.get("segment_ordinal", 0)))
                window_idx = segment_ordinal // RELEVANCE_SEGMENT_BUCKET_SIZE
            bucket = buckets.get(window_idx)
            if bucket is None:
                if is_timed:
                    window_start_ms = window_idx * RELEVANCE_WINDOW_MS
                    window_end_ms = window_start_ms + RELEVANCE_WINDOW_MS
                    formatted_range = format_ms_range(window_start_ms, window_end_ms)
                else:
                    start_ord = window_idx * RELEVANCE_SEGMENT_BUCKET_SIZE
                    end_ord = start_ord + RELEVANCE_SEGMENT_BUCKET_SIZE - 1
                    window_start_ms = start_ms
                    window_end_ms = end_ms
                    formatted_range = f"Trechos {start_ord + 1}–{end_ord + 1}"
                bucket = {
                    "window_index": window_idx,
                    "window_start_ms": window_start_ms,
                    "window_end_ms": window_end_ms,
                    "formatted_range": formatted_range,
                    "insight_count": 0,
                    "max_relevance": 0,
                    "score": 0,
                }
                buckets[window_idx] = bucket
            elif not is_timed:
                bucket["window_start_ms"] = min(bucket["window_start_ms"], start_ms)
                bucket["window_end_ms"] = max(bucket["window_end_ms"], end_ms)
            if window_idx in seen_windows:
                continue
            seen_windows.add(window_idx)
            bucket["insight_count"] += 1
            if relevance > bucket["max_relevance"]:
                bucket["max_relevance"] = relevance
            bucket["score"] += max(1, relevance)

    return [buckets[idx] for idx in sorted(buckets)]


def create_insights_router(db: Database, auth_dep: Any) -> APIRouter:
    """Cria o router autenticado de leitura de insights e detalhes com evidências."""
    router = APIRouter(dependencies=[Depends(auth_dep)])

    @router.get("/v1/sources/{source_id}/insights")
    def get_source_insights(
        source_id: str,
        lens_id: str | None = Query(default=None),
        run_id: str | None = Query(default=None),
        type_filter: str | None = Query(default=None, alias="type"),
        kind: str | None = Query(default=None),
        include_rejected: bool = Query(default=False),
    ) -> dict[str, Any]:
        with db.connect() as conn:
            source_row = conn.execute(
                "SELECT id, kind FROM sources WHERE id = ? AND deleted_at IS NULL",
                (source_id,),
            ).fetchone()
            if source_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Fonte não encontrada.",
                    status_code=404,
                )
            latest_tr = conn.execute(
                """
                SELECT method
                FROM transcripts
                WHERE source_id = ?
                ORDER BY created_at DESC
                LIMIT 1
                """,
                (source_id,),
            ).fetchone()
            source_kind = str(source_row["kind"] or "").strip().lower()
            latest_method = str(latest_tr["method"] or "").strip().lower() if latest_tr else ""
            is_timed = _is_timed_source_kind(source_kind) and latest_method != "document_extract"

            clauses = ["r.source_id = ?"]
            params: list[Any] = [source_id]

            if not include_rejected:
                clauses.append("i.status = 'valid'")

            if lens_id is not None:
                clauses.append("r.lens_id = ?")
                params.append(lens_id)

            if run_id is not None:
                clauses.append("i.run_id = ?")
                params.append(run_id)

            effective_kind = kind if kind is not None else type_filter
            if effective_kind is not None:
                clauses.append("i.kind = ?")
                params.append(effective_kind)

            where_sql = " AND ".join(clauses)
            insight_rows = conn.execute(
                f"""
                {_INSIGHT_SELECT_SQL}
                WHERE {where_sql}
                ORDER BY i.relevance DESC, i.created_at ASC
                """,
                params,
            ).fetchall()

            insight_ids = [row["id"] for row in insight_rows]
            evidence_by_insight = _fetch_evidence_by_insight(
                conn,
                insight_ids,
                is_timed=is_timed,
            )

        items = [
            _build_insight_item(row, evidence_by_insight.get(row["id"], [])) for row in insight_rows
        ]
        relevance_map = _build_relevance_map(items, is_timed=is_timed)
        return {
            "source_id": source_id,
            "source_kind": source_kind,
            "is_timed": is_timed,
            "items": items,
            "relevance_map": relevance_map,
        }

    @router.get("/v1/insights/{insight_id}")
    def get_insight_detail(insight_id: str) -> dict[str, Any]:
        with db.connect() as conn:
            detail_select_sql = _INSIGHT_SELECT_SQL.replace(
                "l.title AS lens_title",
                "l.title AS lens_title, s.kind AS source_kind",
            )
            row = conn.execute(
                f"""
                {detail_select_sql}
                JOIN sources s ON s.id = r.source_id
                WHERE i.id = ? AND s.deleted_at IS NULL
                """,
                (insight_id,),
            ).fetchone()
            if row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Insight não encontrado.",
                    status_code=404,
                )

            evidence_by_insight = _fetch_evidence_by_insight(
                conn,
                [insight_id],
                is_timed=_is_timed_source_kind(str(row["source_kind"] or "")),
            )

            note_rows = conn.execute(
                """
                SELECT id, source_id, insight_id, note, created_at
                FROM user_notes
                WHERE insight_id = ?
                ORDER BY created_at ASC
                """,
                (insight_id,),
            ).fetchall()

        return _build_insight_item(
            row,
            evidence_by_insight.get(insight_id, []),
            include_prompt_hash=True,
            notes=[dict(n) for n in note_rows],
        )

    return router
