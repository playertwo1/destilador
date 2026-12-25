"""Rotas FastAPI de insights, evidências resolvidas e mapa de relevância (§8, §9)."""

from __future__ import annotations

import json
from typing import Any

from fastapi import APIRouter, Depends, Query

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.proof import derive_precision, format_ms_range
from packages.storage.db import Database

RELEVANCE_WINDOW_MS = 60_000


def _has_word_times(raw_json: str | None) -> bool:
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


def _parse_action_json(raw_json: str | None) -> Any:
    if not raw_json:
        return None
    try:
        return json.loads(raw_json)
    except json.JSONDecodeError:
        return None


def _build_evidence_item(row: Any) -> dict[str, Any]:
    start_ms = int(row["start_ms"])
    end_ms = int(row["end_ms"])
    precision = derive_precision(
        str(row["transcript_method"]),
        _has_word_times(row["word_times_json"]),
    )
    quote = row["quote"] if row["quote"] else str(row["segment_text"]).strip()
    return {
        "segment_id": row["segment_id"],
        "source_id": row["source_id"],
        "start_ms": start_ms,
        "end_ms": end_ms,
        "timestamp_precision": str(precision),
        "quote": quote,
        "formatted_range": format_ms_range(start_ms, end_ms),
        "position": int(row["position"]),
    }


def _build_relevance_map(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Agrega relevância em janelas de 60s derivadas exclusivamente de evidências válidas."""
    buckets: dict[int, dict[str, Any]] = {}
    for item in items:
        if item.get("status") != "valid":
            continue
        relevance = int(item.get("relevance", 0))
        seen_windows: set[int] = set()
        for ev in item.get("evidence", []):
            start_ms = int(ev["start_ms"])
            window_idx = start_ms // RELEVANCE_WINDOW_MS
            if window_idx in seen_windows:
                continue
            seen_windows.add(window_idx)
            bucket = buckets.get(window_idx)
            if bucket is None:
                window_start_ms = window_idx * RELEVANCE_WINDOW_MS
                window_end_ms = window_start_ms + RELEVANCE_WINDOW_MS
                bucket = {
                    "window_index": window_idx,
                    "window_start_ms": window_start_ms,
                    "window_end_ms": window_end_ms,
                    "formatted_range": format_ms_range(window_start_ms, window_end_ms),
                    "insight_count": 0,
                    "max_relevance": 0,
                    "score": 0,
                }
                buckets[window_idx] = bucket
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
                "SELECT id FROM sources WHERE id = ? AND deleted_at IS NULL",
                (source_id,),
            ).fetchone()
            if source_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Fonte não encontrada.",
                    status_code=404,
                )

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
                WHERE {where_sql}
                ORDER BY i.relevance DESC, i.created_at ASC
                """,
                params,
            ).fetchall()

            insight_ids = [row["id"] for row in insight_rows]
            evidence_by_insight: dict[str, list[dict[str, Any]]] = {
                ins_id: [] for ins_id in insight_ids
            }

            if insight_ids:
                placeholders = ",".join("?" for _ in insight_ids)
                ev_rows = conn.execute(
                    f"""
                    SELECT
                        e.insight_id,
                        e.segment_id,
                        e.quote,
                        e.position,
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
                    insight_ids,
                ).fetchall()
                for ev_row in ev_rows:
                    evidence_by_insight[ev_row["insight_id"]].append(
                        _build_evidence_item(ev_row)
                    )

        items: list[dict[str, Any]] = []
        for row in insight_rows:
            ins_id = row["id"]
            items.append(
                {
                    "id": ins_id,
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
                    "evidence": evidence_by_insight.get(ins_id, []),
                }
            )

        relevance_map = _build_relevance_map(items)
        return {
            "source_id": source_id,
            "items": items,
            "relevance_map": relevance_map,
        }

    @router.get("/v1/insights/{insight_id}")
    def get_insight_detail(insight_id: str) -> dict[str, Any]:
        with db.connect() as conn:
            row = conn.execute(
                """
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
                JOIN sources s ON s.id = r.source_id
                JOIN lenses l ON l.id = r.lens_id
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

            ev_rows = conn.execute(
                """
                SELECT
                    e.insight_id,
                    e.segment_id,
                    e.quote,
                    e.position,
                    s.start_ms,
                    s.end_ms,
                    s.text AS segment_text,
                    s.word_times_json,
                    t.source_id,
                    t.method AS transcript_method
                FROM evidence e
                JOIN segments s ON s.id = e.segment_id
                JOIN transcripts t ON t.id = s.transcript_id
                WHERE e.insight_id = ?
                ORDER BY e.position ASC, s.start_ms ASC
                """,
                (insight_id,),
            ).fetchall()

            note_rows = conn.execute(
                """
                SELECT id, source_id, insight_id, note, created_at
                FROM user_notes
                WHERE insight_id = ?
                ORDER BY created_at ASC
                """,
                (insight_id,),
            ).fetchall()

        return {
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
            "prompt_hash": row["prompt_hash"],
            "title": row["title"],
            "claim": row["claim"],
            "kind": row["kind"],
            "type": row["kind"],
            "support_kind": row["support_kind"],
            "relevance": int(row["relevance"]),
            "action": _parse_action_json(row["action_json"]),
            "status": row["status"],
            "created_at": row["created_at"],
            "evidence": [_build_evidence_item(ev_row) for ev_row in ev_rows],
            "notes": [dict(n) for n in note_rows],
        }

    return router
