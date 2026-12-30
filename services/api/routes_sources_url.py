"""Rota FastAPI para cadastro de fontes URL/RSS autorizadas com proteção anti-SSRF."""

from __future__ import annotations

import asyncio
import sqlite3
from collections.abc import Callable
from pathlib import Path
from typing import Any, Literal
from urllib.parse import urlsplit

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.url_rss import (
    PinnedAsyncHttpPool,
    ResolverFn,
    SupportedUrlAdapter,
    make_cached_resolver,
    parse_rss_enclosures,
    safe_fetch_with_redirects_async,
)
from packages.providers.youtube_captions import extract_youtube_video_id, is_youtube_host
from packages.storage.db import Database

MAX_BATCH_ITEMS = 50
DEFAULT_MAX_RSS_EPISODES = 10
MAX_RSS_EPISODES = 50
MAX_RSS_FEED_BYTES = 5 * 1024 * 1024
DEFAULT_BATCH_CONCURRENCY = 8
DEFAULT_RSS_TIMEOUT_S = 10.0

RssFetcherFn = Callable[[str, int], tuple[str, bytes, dict[str, str]]]


def _auto_title_from_url(url: str) -> str:
    parsed = urlsplit(url)
    if parsed.hostname and is_youtube_host(parsed.hostname):
        try:
            video_id = extract_youtube_video_id(url)
            return f"YouTube {video_id}"
        except DestiladorError:
            pass
    leaf = Path(parsed.path).name.strip()
    if leaf:
        stem = Path(leaf).stem.replace("_", " ").replace("-", " ").strip()
        if stem:
            return " ".join(stem.split())
        return leaf
    if parsed.hostname:
        return parsed.hostname
    return url


class SourceUrlCreateRequest(BaseModel):
    """Payload de criação de fonte via URL direta, artigo web, YouTube ou feed RSS autorizado."""

    model_config = ConfigDict(extra="forbid")

    kind: Literal["url", "rss", "article", "youtube"]
    url: str = Field(min_length=1, max_length=2048)
    title: str = Field(min_length=1, max_length=500)
    language: str = Field(default="pt", min_length=2, max_length=16)
    permission_basis: str = Field(default="user_confirmed", min_length=1, max_length=64)
    permission_confirmed: bool = False
    external_id: str | None = Field(default=None, max_length=255)


class SourceUrlBatchItemRequest(BaseModel):
    """Entrada individual de criação em lote via URL direta, artigo web, YouTube ou feed RSS."""

    model_config = ConfigDict(extra="forbid")

    kind: Literal["url", "rss", "article", "youtube"]
    url: str = Field(min_length=1, max_length=2048)
    title: str | None = Field(default=None, max_length=500)
    language: str | None = Field(default=None, min_length=2, max_length=16)
    external_id: str | None = Field(default=None, max_length=255)
    max_episodes: int | None = Field(default=None, ge=1, le=MAX_RSS_EPISODES)


class SourceUrlBatchCreateRequest(BaseModel):
    """Payload de criação em lote de até 50 URLs ou feeds RSS autorizados."""

    model_config = ConfigDict(extra="forbid")

    items: list[SourceUrlBatchItemRequest] = Field(min_length=1, max_length=MAX_BATCH_ITEMS)
    language: str = Field(default="pt", min_length=2, max_length=16)
    permission_basis: str = Field(default="user_confirmed", min_length=1, max_length=64)
    permission_confirmed: bool = False
    max_episodes: int = Field(default=DEFAULT_MAX_RSS_EPISODES, ge=1, le=MAX_RSS_EPISODES)
    expand_rss: bool = True


def _find_duplicate_source_id_conn(
    conn: sqlite3.Connection,
    canonical_url: str,
    external_id: str | None,
) -> str | None:
    if external_id is not None:
        dup_row = conn.execute(
            """
            SELECT id
            FROM sources
            WHERE deleted_at IS NULL
              AND (canonical_url = ? OR external_id = ?)
            LIMIT 1
            """,
            (canonical_url, external_id),
        ).fetchone()
    else:
        dup_row = conn.execute(
            """
            SELECT id
            FROM sources
            WHERE deleted_at IS NULL
              AND canonical_url = ?
            LIMIT 1
            """,
            (canonical_url,),
        ).fetchone()
    return str(dup_row["id"]) if dup_row is not None else None


def _insert_url_source_conn(
    conn: sqlite3.Connection,
    *,
    kind: str,
    canonical_url: str,
    external_id: str | None,
    title: str,
    duration_ms: int | None,
    language: str,
    permission_basis: str,
) -> str:
    source_id = new_uuid()
    created_at = utc_now_iso()
    conn.execute(
        """
        INSERT INTO sources (
            id, kind, canonical_url, external_id, title, duration_ms,
            language, permission_basis, created_at, deleted_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
        """,
        (
            source_id,
            kind,
            canonical_url,
            external_id,
            title,
            duration_ms,
            language,
            permission_basis,
            created_at,
        ),
    )
    conn.execute(
        """
        INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
        VALUES ('source', ?, ?, ?, '')
        """,
        (source_id, source_id, title),
    )
    return source_id


def create_sources_url_router(
    db: Database,
    auth_dep: Any,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
    rss_fetcher: RssFetcherFn | None = None,
    batch_concurrency: int = DEFAULT_BATCH_CONCURRENCY,
    rss_timeout_s: float = DEFAULT_RSS_TIMEOUT_S,
) -> APIRouter:
    """Cria o router autenticado de `POST /v1/sources` e `POST /v1/sources/batch`."""
    router = APIRouter(dependencies=[Depends(auth_dep)])
    adapter = SupportedUrlAdapter(allowed_hosts=allowed_hosts, resolver=resolver)
    effective_concurrency = max(1, int(batch_concurrency))

    async def _fetch_rss_async(
        url: str,
        max_bytes: int,
        *,
        req_resolver: ResolverFn | None = None,
        pool: PinnedAsyncHttpPool | None = None,
    ) -> tuple[str, bytes, dict[str, str]]:
        if rss_fetcher is not None:
            try:
                return await asyncio.wait_for(
                    asyncio.to_thread(rss_fetcher, url, max_bytes),
                    timeout=rss_timeout_s,
                )
            except TimeoutError as exc:
                raise DestiladorError(
                    ErrorCode.SERVICE_UNAVAILABLE,
                    "Tempo limite excedido ao buscar feed RSS.",
                    status_code=504,
                    retryable=True,
                ) from exc
        return await safe_fetch_with_redirects_async(
            url,
            max_bytes=max_bytes,
            timeout_s=rss_timeout_s,
            resolver=req_resolver if req_resolver is not None else resolver,
            pool=pool,
        )

    @router.post("/v1/sources", status_code=201)
    def post_source_url(payload: SourceUrlCreateRequest, request: Request) -> Any:
        if not payload.permission_confirmed:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Confirmação explícita de permissão é obrigatória.",
                status_code=422,
            )

        clean_title = payload.title.strip()
        if not clean_title:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "O campo title não pode ser vazio.",
                status_code=422,
            )

        canonical_url = adapter.classify_and_validate(payload.url, kind=payload.kind)
        external_id = payload.external_id.strip() if payload.external_id else None
        if external_id == "":
            external_id = None
        if payload.kind == "youtube":
            external_id = extract_youtube_video_id(canonical_url)

        dup_id: str | None = None
        source_id: str | None = None
        try:
            with db.write_transaction() as conn:
                dup_id = _find_duplicate_source_id_conn(conn, canonical_url, external_id)
                if dup_id is None:
                    source_id = _insert_url_source_conn(
                        conn,
                        kind=payload.kind,
                        canonical_url=canonical_url,
                        external_id=external_id,
                        title=clean_title,
                        duration_ms=None,
                        language=payload.language,
                        permission_basis=payload.permission_basis,
                    )
        except sqlite3.IntegrityError:
            with db.connect() as conn:
                dup_id = _find_duplicate_source_id_conn(conn, canonical_url, external_id)
            if dup_id is None:
                raise

        if dup_id is not None:
            req_id = getattr(request.state, "request_id", "req_unknown")
            return JSONResponse(
                status_code=409,
                content={
                    "error": {
                        "code": ErrorCode.CONFLICT,
                        "message": "Fonte duplicada já cadastrada.",
                        "retryable": False,
                        "request_id": req_id,
                    },
                    "existing_source_id": dup_id,
                },
                headers={"X-Request-Id": req_id},
            )

        assert source_id is not None
        response_payload: dict[str, Any] = {
            "source_id": source_id,
            "canonical_url": canonical_url,
            "kind": payload.kind,
            "title": clean_title,
            "language": payload.language,
        }
        if external_id is not None:
            response_payload["external_id"] = external_id
        return response_payload

    @router.post("/v1/sources/batch", status_code=201)
    async def post_source_url_batch(payload: SourceUrlBatchCreateRequest) -> dict[str, Any]:
        if not payload.permission_confirmed:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Confirmação explícita de permissão é obrigatória.",
                status_code=422,
            )

        cached_resolver = make_cached_resolver(resolver)
        batch_adapter = SupportedUrlAdapter(
            allowed_hosts=allowed_hosts,
            resolver=cached_resolver,
        )
        sem = asyncio.Semaphore(effective_concurrency)

        async def _process_item(
            idx: int,
            item: SourceUrlBatchItemRequest,
            pool: PinnedAsyncHttpPool,
        ) -> list[dict[str, Any]]:
            async with sem:
                item_language = (item.language or payload.language).strip()
                try:
                    canonical_url = await asyncio.to_thread(
                        batch_adapter.classify_and_validate,
                        item.url,
                        kind=item.kind,
                    )
                except DestiladorError as exc:
                    return [
                        {
                            "type": "error",
                            "payload": {
                                "index": idx,
                                "kind": item.kind,
                                "url": item.url,
                                "status": "error",
                                "error": {
                                    "code": exc.code,
                                    "message": exc.message,
                                },
                            },
                        }
                    ]

                if item.kind == "rss" and payload.expand_rss:
                    ep_cap = min(item.max_episodes or payload.max_episodes, MAX_RSS_EPISODES)
                    try:
                        _, rss_body, _ = await _fetch_rss_async(
                            canonical_url,
                            MAX_RSS_FEED_BYTES,
                            req_resolver=cached_resolver,
                            pool=pool,
                        )
                        episodes = await asyncio.to_thread(
                            parse_rss_enclosures,
                            rss_body,
                            resolver=cached_resolver,
                            max_episodes=ep_cap,
                        )
                    except DestiladorError as exc:
                        return [
                            {
                                "type": "error",
                                "payload": {
                                    "index": idx,
                                    "kind": "rss",
                                    "url": canonical_url,
                                    "status": "error",
                                    "error": {
                                        "code": exc.code,
                                        "message": exc.message,
                                    },
                                },
                            }
                        ]

                    if not episodes:
                        return [
                            {
                                "type": "error",
                                "payload": {
                                    "index": idx,
                                    "kind": "rss",
                                    "url": canonical_url,
                                    "status": "error",
                                    "error": {
                                        "code": ErrorCode.NOT_FOUND,
                                        "message": (
                                            "Feed RSS não contém enclosures de mídia válidos."
                                        ),
                                    },
                                },
                            }
                        ]

                    out: list[dict[str, Any]] = []
                    for ep_idx, ep in enumerate(episodes[:ep_cap]):
                        ep_url = str(ep["enclosure_url"])
                        ep_guid = str(ep["guid"]).strip() if ep.get("guid") else None
                        if ep_guid == "":
                            ep_guid = None
                        ep_title = str(ep.get("title") or "").strip() or _auto_title_from_url(
                            ep_url
                        )
                        ep_duration = ep.get("duration_ms")
                        out.append(
                            {
                                "type": "candidate",
                                "index": idx,
                                "episode_index": ep_idx,
                                "feed_url": canonical_url,
                                "kind": "url",
                                "raw_url": ep_url,
                                "canonical_url": ep_url,
                                "external_id": ep_guid,
                                "title": ep_title,
                                "duration_ms": ep_duration
                                if isinstance(ep_duration, int)
                                else None,
                                "language": item_language,
                            }
                        )
                    return out

                clean_title = (item.title or "").strip() or _auto_title_from_url(canonical_url)
                external_id = item.external_id.strip() if item.external_id else None
                if external_id == "":
                    external_id = None
                if item.kind == "youtube":
                    external_id = extract_youtube_video_id(canonical_url)
                return [
                    {
                        "type": "candidate",
                        "index": idx,
                        "episode_index": None,
                        "feed_url": None,
                        "kind": item.kind,
                        "raw_url": item.url,
                        "canonical_url": canonical_url,
                        "external_id": external_id,
                        "title": clean_title,
                        "duration_ms": None,
                        "language": item_language,
                    }
                ]

        # Fase 1: validação, fetch e parse RSS concorrentes fora de transações SQLite.
        async with PinnedAsyncHttpPool() as pool:
            per_item_entries = await asyncio.gather(
                *(_process_item(idx, item, pool) for idx, item in enumerate(payload.items))
            )

        entries: list[dict[str, Any]] = []
        candidate_urls: list[str] = []
        candidate_ext_ids: list[str] = []
        for item_entries in per_item_entries:
            for entry in item_entries:
                entries.append(entry)
                if entry["type"] == "candidate":
                    candidate_urls.append(str(entry["canonical_url"]))
                    if entry["external_id"] is not None:
                        candidate_ext_ids.append(str(entry["external_id"]))

        # Fase 2: deduplicação e inserção em lote em transação BEGIN IMMEDIATE.
        def _persist_batch_phase2() -> dict[str, Any]:
            results: list[dict[str, Any]] = []
            created_source_ids: list[str] = []
            created_count = 0
            duplicate_count = 0
            error_count = 0

            existing_by_url: dict[str, str] = {}
            existing_by_ext: dict[str, str] = {}
            unique_urls = list(dict.fromkeys(candidate_urls))
            unique_exts = list(dict.fromkeys(candidate_ext_ids))

            if unique_urls or unique_exts:
                with db.write_transaction() as conn:
                    for start in range(0, len(unique_urls), 500):
                        chunk = unique_urls[start : start + 500]
                        placeholders = ",".join("?" for _ in chunk)
                        rows = conn.execute(
                            f"""
                            SELECT canonical_url, id
                            FROM sources
                            WHERE deleted_at IS NULL AND canonical_url IN ({placeholders})
                            """,
                            chunk,
                        ).fetchall()
                        for row in rows:
                            key = str(row["canonical_url"])
                            if key not in existing_by_url:
                                existing_by_url[key] = str(row["id"])

                    for start in range(0, len(unique_exts), 500):
                        chunk = unique_exts[start : start + 500]
                        placeholders = ",".join("?" for _ in chunk)
                        rows = conn.execute(
                            f"""
                            SELECT external_id, id
                            FROM sources
                            WHERE deleted_at IS NULL AND external_id IN ({placeholders})
                            """,
                            chunk,
                        ).fetchall()
                        for row in rows:
                            key = str(row["external_id"])
                            if key not in existing_by_ext:
                                existing_by_ext[key] = str(row["id"])

                    for entry in entries:
                        if entry["type"] == "error":
                            error_count += 1
                            results.append(entry["payload"])
                            continue

                        c_url = str(entry["canonical_url"])
                        c_ext = entry["external_id"]
                        dup_id = existing_by_url.get(c_url)
                        if dup_id is None and c_ext is not None:
                            dup_id = existing_by_ext.get(str(c_ext))

                        if dup_id is None:
                            try:
                                source_id = _insert_url_source_conn(
                                    conn,
                                    kind=str(entry["kind"]),
                                    canonical_url=c_url,
                                    external_id=c_ext,
                                    title=str(entry["title"]),
                                    duration_ms=entry["duration_ms"],
                                    language=str(entry["language"]),
                                    permission_basis=payload.permission_basis,
                                )
                            except sqlite3.IntegrityError:
                                dup_id = _find_duplicate_source_id_conn(conn, c_url, c_ext)
                                if dup_id is None:
                                    raise

                        if dup_id is not None:
                            duplicate_count += 1
                            existing_by_url[c_url] = dup_id
                            if c_ext is not None:
                                existing_by_ext[str(c_ext)] = dup_id
                            dup_payload: dict[str, Any] = {
                                "index": entry["index"],
                                "kind": entry["kind"],
                                "url": entry["raw_url"],
                                "canonical_url": c_url,
                                "title": entry["title"],
                                "language": entry["language"],
                                "status": "duplicate",
                                "existing_source_id": dup_id,
                                "message": "Fonte duplicada já cadastrada.",
                            }
                            if entry["episode_index"] is not None:
                                dup_payload["episode_index"] = entry["episode_index"]
                                dup_payload["feed_url"] = entry["feed_url"]
                            results.append(dup_payload)
                            continue

                        existing_by_url[c_url] = source_id
                        if c_ext is not None:
                            existing_by_ext[str(c_ext)] = source_id

                        created_count += 1
                        created_source_ids.append(source_id)
                        created_payload: dict[str, Any] = {
                            "index": entry["index"],
                            "kind": entry["kind"],
                            "url": entry["raw_url"],
                            "canonical_url": c_url,
                            "source_id": source_id,
                            "title": entry["title"],
                            "language": entry["language"],
                            "status": "created",
                        }
                        if entry["episode_index"] is not None:
                            created_payload["episode_index"] = entry["episode_index"]
                            created_payload["feed_url"] = entry["feed_url"]
                        results.append(created_payload)
            else:
                for entry in entries:
                    error_count += 1
                    results.append(entry["payload"])

            return {
                "total": len(results),
                "created_count": created_count,
                "duplicate_count": duplicate_count,
                "error_count": error_count,
                "source_ids": created_source_ids,
                "items": results,
            }

        return await asyncio.to_thread(_persist_batch_phase2)

    return router
