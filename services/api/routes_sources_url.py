"""Rota FastAPI para cadastro de fontes URL/RSS autorizadas com proteção anti-SSRF."""

from __future__ import annotations

from typing import Any, Literal

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.url_rss import ResolverFn, SupportedUrlAdapter
from packages.storage.db import Database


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


def create_sources_url_router(
    db: Database,
    auth_dep: Any,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> APIRouter:
    """Cria o router autenticado de `POST /v1/sources` para fontes URL e RSS."""
    router = APIRouter(dependencies=[Depends(auth_dep)])
    adapter = SupportedUrlAdapter(allowed_hosts=allowed_hosts, resolver=resolver)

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

        if dup_row is not None:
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
                    "existing_source_id": dup_row["id"],
                },
                headers={"X-Request-Id": req_id},
            )

        source_id = new_uuid()
        created_at = utc_now_iso()

        with db.connect() as conn:
            conn.execute(
                """
                INSERT INTO sources (
                    id, kind, canonical_url, external_id, title, duration_ms,
                    language, permission_basis, created_at, deleted_at
                )
                VALUES (?, ?, ?, ?, ?, NULL, ?, ?, ?, NULL)
                """,
                (
                    source_id,
                    payload.kind,
                    canonical_url,
                    external_id,
                    clean_title,
                    payload.language,
                    payload.permission_basis,
                    created_at,
                ),
            )
            conn.execute(
                """
                INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                VALUES ('source', ?, ?, ?, '')
                """,
                (source_id, source_id, clean_title),
            )

        return {
            "source_id": source_id,
            "canonical_url": canonical_url,
            "kind": payload.kind,
            "title": clean_title,
            "language": payload.language,
        }

    return router
