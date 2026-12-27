"""Rotas FastAPI autenticadas de busca FTS5/híbrida e purge de fontes (§8, §9, AC-10, AC-13)."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from fastapi import APIRouter, Depends
from pydantic import BaseModel, ConfigDict, Field, field_validator

from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.search import MAX_SEARCH_LIMIT, purge_deleted_source, search_library


class SearchFiltersIn(BaseModel):
    """Filtros aplicados antes do retrieval lexical e vetorial."""

    model_config = ConfigDict(extra="forbid")

    lens_id: str | None = None
    language: str | None = None
    kind: str | None = None
    type: str | None = None
    entity_type: str | None = None
    collection_id: str | None = None
    tag_ids: list[str] | None = None

    @field_validator("tag_ids")
    @classmethod
    def _validate_filter_tag_ids_len(cls, v: list[str] | None) -> list[str] | None:
        if v is not None and len(v) > 100:
            raise ValueError("tag_ids pode conter no máximo 100 itens.")
        return v


class SearchRequestIn(BaseModel):
    """Payload de entrada de `POST /v1/search`."""

    model_config = ConfigDict(extra="forbid")

    query: str = Field(min_length=1, max_length=2000)
    scope_source_ids: list[str] | None = None
    collection_id: str | None = Field(default=None, max_length=128)
    tag_ids: list[str] | None = None
    filters: SearchFiltersIn | None = None
    limit: int = Field(default=20, ge=1, le=MAX_SEARCH_LIMIT)
    vector_enabled: bool = False
    embedding_model_id: str | None = None
    query_vector: list[float] | None = None

    @field_validator("scope_source_ids")
    @classmethod
    def _validate_scope_len(cls, v: list[str] | None) -> list[str] | None:
        if v is not None and len(v) > 500:
            raise ValueError("scope_source_ids pode conter no máximo 500 itens.")
        return v

    @field_validator("tag_ids")
    @classmethod
    def _validate_tag_ids_len(cls, v: list[str] | None) -> list[str] | None:
        if v is not None and len(v) > 100:
            raise ValueError("tag_ids pode conter no máximo 100 itens.")
        return v


def create_search_router(
    db: Database,
    blobs: BlobStore,
    auth_dep: Any,
    exports_dir: Path | None = None,
) -> APIRouter:
    """Cria o router autenticado para busca e purge completo de fontes."""
    router = APIRouter(dependencies=[Depends(auth_dep)])

    @router.post("/v1/search")
    def post_search(payload: SearchRequestIn) -> dict[str, Any]:
        filters = payload.filters
        effective_kind = None
        lens_id = None
        language = None
        entity_type = None
        collection_id = payload.collection_id
        tag_ids = payload.tag_ids
        if filters is not None:
            lens_id = filters.lens_id
            language = filters.language
            effective_kind = filters.kind if filters.kind is not None else filters.type
            entity_type = filters.entity_type
            if collection_id is None and filters.collection_id is not None:
                collection_id = filters.collection_id
            if tag_ids is None and filters.tag_ids is not None:
                tag_ids = filters.tag_ids

        return search_library(
            db,
            payload.query,
            scope_source_ids=payload.scope_source_ids,
            collection_id=collection_id,
            tag_ids=tag_ids,
            lens_id=lens_id,
            language=language,
            kind=effective_kind,
            entity_type=entity_type,
            limit=payload.limit,
            vector_enabled=payload.vector_enabled,
            embedding_model_id=payload.embedding_model_id,
            query_vector=payload.query_vector,
        )

    @router.post("/v1/sources/{source_id}/purge")
    def post_purge_source(source_id: str) -> dict[str, Any]:
        return purge_deleted_source(db, blobs, source_id, exports_dir=exports_dir)

    return router
