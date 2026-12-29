"""Rotas FastAPI autenticadas para destaques manuais e streaming de mídia local."""

from __future__ import annotations

from pathlib import Path
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, Query
from fastapi.responses import FileResponse, Response

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import (
    HighlightCreate,
    HighlightDeleteOut,
    HighlightListOut,
    HighlightOut,
    HighlightReviewIn,
    HighlightUpdateIn,
)
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import HighlightRepository, SourceRepository


def create_highlights_router(
    db: Database,
    blobs: BlobStore,
    auth_dep: Any,
) -> APIRouter:
    """Cria o router autenticado de destaques manuais e streaming de mídia retida."""
    router = APIRouter(dependencies=[Depends(auth_dep)])
    highlights_repo = HighlightRepository(db)
    sources_repo = SourceRepository(db)

    @router.get(
        "/v1/highlights",
        response_model=HighlightListOut,
    )
    def list_all_highlights(
        source_id: Annotated[str | None, Query()] = None,
        collection_id: Annotated[str | None, Query()] = None,
        tag_ids: Annotated[list[str] | None, Query()] = None,
        review_status: Annotated[Literal["active", "mastered", "archived"] | None, Query()] = None,
        limit: Annotated[int, Query(ge=1, le=200)] = 50,
        offset: Annotated[int, Query(ge=0)] = 0,
    ) -> dict[str, Any]:
        return highlights_repo.list_all_highlights(
            source_id=source_id,
            collection_id=collection_id,
            tag_ids=tag_ids,
            review_status=review_status,
            limit=limit,
            offset=offset,
        )

    @router.get(
        "/v1/highlights/review",
        response_model=list[HighlightOut],
    )
    def list_highlight_review_queue(
        limit: Annotated[int, Query(ge=1, le=50)] = 5,
        collection_id: Annotated[str | None, Query()] = None,
        tag_ids: Annotated[list[str] | None, Query()] = None,
    ) -> list[dict[str, Any]]:
        return highlights_repo.list_review_queue(
            limit=limit,
            collection_id=collection_id,
            tag_ids=tag_ids,
        )

    @router.post(
        "/v1/highlights/{highlight_id}/review",
        response_model=HighlightOut,
    )
    def review_highlight(
        highlight_id: str,
        payload: HighlightReviewIn,
    ) -> dict[str, Any]:
        return highlights_repo.record_highlight_review(
            highlight_id=highlight_id,
            action=payload.action,
        )

    @router.get(
        "/v1/sources/{source_id}/highlights",
        response_model=list[HighlightOut],
    )
    def list_highlights(source_id: str) -> list[dict[str, Any]]:
        source = sources_repo.get_source(source_id)
        if not source:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )
        return highlights_repo.list_highlights(source_id)

    @router.post(
        "/v1/sources/{source_id}/highlights",
        response_model=HighlightOut,
        status_code=201,
    )
    def create_highlight(
        source_id: str,
        payload: HighlightCreate,
    ) -> dict[str, Any]:
        return highlights_repo.create_highlight(
            source_id=source_id,
            segment_id=payload.segment_id,
            note=payload.note,
            quote=payload.quote,
        )

    @router.patch(
        "/v1/highlights/{highlight_id}",
        response_model=HighlightOut,
    )
    def update_highlight(
        highlight_id: str,
        payload: HighlightUpdateIn,
    ) -> dict[str, Any]:
        return highlights_repo.update_highlight_note(
            highlight_id=highlight_id,
            note=payload.note,
        )

    @router.delete(
        "/v1/highlights/{highlight_id}",
        response_model=HighlightDeleteOut,
    )
    def delete_highlight(highlight_id: str) -> dict[str, Any]:
        deleted = highlights_repo.delete_highlight(highlight_id)
        if not deleted:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Destaque não encontrado.",
                status_code=404,
            )
        return {"id": highlight_id, "deleted": True}

    def _resolve_retained_media(source_id: str) -> tuple[Path, str]:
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

            asset_row = conn.execute(
                """
                SELECT safe_relative_path, mime
                FROM media_assets
                WHERE source_id = ?
                  AND retained = 1
                  AND (LOWER(mime) LIKE 'audio/%' OR LOWER(mime) LIKE 'video/%')
                ORDER BY created_at DESC
                LIMIT 1
                """,
                (source_id,),
            ).fetchone()

        if asset_row is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Mídia local retida não encontrada para esta fonte.",
                status_code=404,
            )

        media_path = blobs.get_path(str(asset_row["safe_relative_path"]))
        if not media_path.exists() or not media_path.is_file():
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Arquivo de mídia local não encontrado no armazenamento.",
                status_code=404,
            )

        return media_path, str(asset_row["mime"])

    @router.head("/v1/sources/{source_id}/media")
    def head_source_media(source_id: str) -> Response:
        media_path, mime = _resolve_retained_media(source_id)
        return Response(
            status_code=200,
            headers={
                "Content-Type": mime,
                "Content-Length": str(media_path.stat().st_size),
            },
        )

    @router.get("/v1/sources/{source_id}/media")
    def stream_source_media(source_id: str) -> FileResponse:
        media_path, mime = _resolve_retained_media(source_id)
        return FileResponse(
            path=media_path,
            media_type=mime,
        )

    return router
