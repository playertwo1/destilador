"""Rota FastAPI para cadastro de fontes URL/RSS autorizadas com proteção anti-SSRF."""

from __future__ import annotations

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
    ResolverFn,
    SupportedUrlAdapter,
    parse_rss_enclosures,
    safe_fetch_with_redirects,
)
from packages.storage.db import Database

MAX_BATCH_ITEMS = 50
DEFAULT_MAX_RSS_EPISODES = 10
MAX_RSS_EPISODES = 50
MAX_RSS_FEED_BYTES = 5 * 1024 * 1024

RssFetcherFn = Callable[[str, int], tuple[str, bytes, dict[str, str]]]


def _auto_title_from_url(url: str) -> str:
    parsed = urlsplit(url)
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
    """Payload de criação de fonte via URL direta ou feed RSS autorizado."""

    model_config = ConfigDict(extra="forbid")

    kind: Literal["url", "rss"]
    url: str = Field(min_length=1, max_length=2048)
    title: str = Field(min_length=1, max_length=500)
    language: str = Field(default="pt", min_length=2, max_length=16)
    permission_basis: str = Field(default="user_confirmed", min_length=1, max_length=64)
    permission_confirmed: bool = False
    external_id: str | None = Field(default=None, max_length=255)


class SourceUrlBatchItemRequest(BaseModel):
    """Entrada individual de criação em lote via URL direta ou feed RSS."""

    model_config = ConfigDict(extra="forbid")

    kind: Literal["url", "rss"]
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


def _find_duplicate_source_id(
    db: Database,
    canonical_url: str,
    external_id: str | None,
) -> str | None:
    with db.connect() as conn:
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


def _insert_url_source(
    db: Database,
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
    with db.connect() as conn:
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
) -> APIRouter:
    """Cria o router autenticado de `POST /v1/sources` e `POST /v1/sources/batch`."""
    router = APIRouter(dependencies=[Depends(auth_dep)])
    adapter = SupportedUrlAdapter(allowed_hosts=allowed_hosts, resolver=resolver)

    def _fetch_rss(url: str, max_bytes: int) -> tuple[str, bytes, dict[str, str]]:
        if rss_fetcher is not None:
            return rss_fetcher(url, max_bytes)
        return safe_fetch_with_redirects(url, max_bytes=max_bytes, resolver=resolver)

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

        dup_id = _find_duplicate_source_id(db, canonical_url, external_id)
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

        source_id = _insert_url_source(
            db,
            kind=payload.kind,
            canonical_url=canonical_url,
            external_id=external_id,
            title=clean_title,
            duration_ms=None,
            language=payload.language,
            permission_basis=payload.permission_basis,
        )

        return {
            "source_id": source_id,
            "canonical_url": canonical_url,
            "kind": payload.kind,
            "title": clean_title,
            "language": payload.language,
        }

    @router.post("/v1/sources/batch", status_code=201)
    def post_source_url_batch(payload: SourceUrlBatchCreateRequest) -> dict[str, Any]:
        if not payload.permission_confirmed:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Confirmação explícita de permissão é obrigatória.",
                status_code=422,
            )

        results: list[dict[str, Any]] = []
        created_source_ids: list[str] = []
        created_count = 0
        duplicate_count = 0
        error_count = 0

        for idx, item in enumerate(payload.items):
            item_language = (item.language or payload.language).strip()
            try:
                canonical_url = adapter.classify_and_validate(item.url, kind=item.kind)
            except DestiladorError as exc:
                error_count += 1
                results.append(
                    {
                        "index": idx,
                        "kind": item.kind,
                        "url": item.url,
                        "status": "error",
                        "error": {
                            "code": exc.code,
                            "message": exc.message,
                        },
                    }
                )
                continue

            if item.kind == "rss" and payload.expand_rss:
                try:
                    _, rss_body, _ = _fetch_rss(canonical_url, MAX_RSS_FEED_BYTES)
                    episodes = parse_rss_enclosures(rss_body, resolver=resolver)
                except DestiladorError as exc:
                    error_count += 1
                    results.append(
                        {
                            "index": idx,
                            "kind": "rss",
                            "url": canonical_url,
                            "status": "error",
                            "error": {
                                "code": exc.code,
                                "message": exc.message,
                            },
                        }
                    )
                    continue

                if not episodes:
                    error_count += 1
                    results.append(
                        {
                            "index": idx,
                            "kind": "rss",
                            "url": canonical_url,
                            "status": "error",
                            "error": {
                                "code": ErrorCode.NOT_FOUND,
                                "message": "Feed RSS não contém enclosures de mídia válidos.",
                            },
                        }
                    )
                    continue

                ep_cap = min(item.max_episodes or payload.max_episodes, MAX_RSS_EPISODES)
                for ep_idx, ep in enumerate(episodes[:ep_cap]):
                    ep_url = str(ep["enclosure_url"])
                    ep_guid = str(ep["guid"]).strip() if ep.get("guid") else None
                    if ep_guid == "":
                        ep_guid = None
                    ep_title = str(ep.get("title") or "").strip() or _auto_title_from_url(ep_url)
                    ep_duration = ep.get("duration_ms")

                    dup_id = _find_duplicate_source_id(db, ep_url, ep_guid)
                    if dup_id is not None:
                        duplicate_count += 1
                        results.append(
                            {
                                "index": idx,
                                "episode_index": ep_idx,
                                "feed_url": canonical_url,
                                "kind": "url",
                                "url": ep_url,
                                "canonical_url": ep_url,
                                "title": ep_title,
                                "language": item_language,
                                "status": "duplicate",
                                "existing_source_id": dup_id,
                                "message": "Fonte duplicada já cadastrada.",
                            }
                        )
                        continue

                    source_id = _insert_url_source(
                        db,
                        kind="url",
                        canonical_url=ep_url,
                        external_id=ep_guid,
                        title=ep_title,
                        duration_ms=ep_duration if isinstance(ep_duration, int) else None,
                        language=item_language,
                        permission_basis=payload.permission_basis,
                    )
                    created_count += 1
                    created_source_ids.append(source_id)
                    results.append(
                        {
                            "index": idx,
                            "episode_index": ep_idx,
                            "feed_url": canonical_url,
                            "kind": "url",
                            "url": ep_url,
                            "canonical_url": ep_url,
                            "source_id": source_id,
                            "title": ep_title,
                            "language": item_language,
                            "status": "created",
                        }
                    )
                continue

            clean_title = (item.title or "").strip() or _auto_title_from_url(canonical_url)
            external_id = item.external_id.strip() if item.external_id else None
            if external_id == "":
                external_id = None

            dup_id = _find_duplicate_source_id(db, canonical_url, external_id)
            if dup_id is not None:
                duplicate_count += 1
                results.append(
                    {
                        "index": idx,
                        "kind": item.kind,
                        "url": item.url,
                        "canonical_url": canonical_url,
                        "title": clean_title,
                        "language": item_language,
                        "status": "duplicate",
                        "existing_source_id": dup_id,
                        "message": "Fonte duplicada já cadastrada.",
                    }
                )
                continue

            source_id = _insert_url_source(
                db,
                kind=item.kind,
                canonical_url=canonical_url,
                external_id=external_id,
                title=clean_title,
                duration_ms=None,
                language=item_language,
                permission_basis=payload.permission_basis,
            )
            created_count += 1
            created_source_ids.append(source_id)
            results.append(
                {
                    "index": idx,
                    "kind": item.kind,
                    "url": item.url,
                    "canonical_url": canonical_url,
                    "source_id": source_id,
                    "title": clean_title,
                    "language": item_language,
                    "status": "created",
                }
            )

        return {
            "total": len(results),
            "created_count": created_count,
            "duplicate_count": duplicate_count,
            "error_count": error_count,
            "source_ids": created_source_ids,
            "items": results,
        }

    return router
