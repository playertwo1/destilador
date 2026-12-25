"""Rotas FastAPI autenticadas para destaques manuais e streaming de mídia local."""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends
from fastapi.responses import FileResponse

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import HighlightCreate, HighlightDeleteOut, HighlightOut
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

    @router.get("/v1/sources/{source_id}/media")
    def stream_source_media(source_id: str) -> FileResponse:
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

        return FileResponse(
            path=media_path,
            media_type=str(asset_row["mime"]),
        )

    return router
