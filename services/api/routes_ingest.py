"""Rotas FastAPI de ingestão: preflight, upload streaming limitado e leitura de transcrições."""

from __future__ import annotations

import os
import tempfile
from pathlib import Path
from typing import Annotated, Any

from fastapi import APIRouter, Depends, File, Form, Query, Request, UploadFile
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.media_validator import (
    DEFAULT_MAX_DURATION_MS,
    DEFAULT_MAX_UPLOAD_BYTES,
    SUBTITLE_EXTENSIONS,
    preflight_check,
    stream_upload_to_tempfile,
    validate_filename_and_extension,
    validate_magic_bytes,
)
from packages.providers.subtitles import parse_subtitles, persist_subtitle_transcript
from packages.storage.blobs import BlobStore
from packages.storage.db import Database


def _store_tempfile_in_blobs(
    blobs: BlobStore, src_path: Path, sha256: str, ext: str
) -> tuple[str, str]:
    """Armazena arquivo temporário no BlobStore em chunks com escrita atômica (O(1) RAM)."""
    safe_ext = blobs._normalize_ext(ext)
    rel_path = f"{sha256[:2]}/{sha256[2:4]}/{sha256}{safe_ext}"
    dest = blobs.get_path(rel_path)
    if dest.exists():
        return sha256, rel_path

    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp_dest: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as out_fh:
            tmp_dest = Path(out_fh.name)
            with src_path.open("rb") as in_fh:
                while True:
                    chunk = in_fh.read(1024 * 1024)
                    if not chunk:
                        break
                    out_fh.write(chunk)
            out_fh.flush()
            os.fsync(out_fh.fileno())
        os.replace(tmp_dest, dest)
        tmp_dest = None
    finally:
        if tmp_dest is not None and tmp_dest.exists():
            tmp_dest.unlink(missing_ok=True)
    return sha256, rel_path


class PreflightRequest(BaseModel):
    """Payload de verificação prévia de fonte antes do envio integral."""

    model_config = ConfigDict(extra="forbid")

    kind: str = Field(min_length=1, max_length=32)
    filename: str | None = Field(default=None, max_length=255)
    size_bytes: int | None = Field(default=None, ge=0)
    language: str = Field(default="pt-BR", min_length=2, max_length=16)
    permission_confirmed: bool = False
    url: str | None = Field(default=None, max_length=2048)
    max_duration_ms: int = Field(default=DEFAULT_MAX_DURATION_MS, ge=1)


def create_ingest_router(
    db: Database,
    blobs: BlobStore,
    auth_dep: Any,
    max_upload_bytes: int = DEFAULT_MAX_UPLOAD_BYTES,
) -> APIRouter:
    """Cria o router autenticado de preflight, upload e leitura de transcrições."""
    router = APIRouter(dependencies=[Depends(auth_dep)])

    @router.post("/v1/sources/preflight")
    def post_preflight(payload: PreflightRequest) -> dict[str, Any]:
        return preflight_check(
            kind=payload.kind,
            filename=payload.filename,
            size_bytes=payload.size_bytes,
            language=payload.language,
            permission_confirmed=payload.permission_confirmed,
            url=payload.url,
            max_bytes=max_upload_bytes,
            max_duration_ms=payload.max_duration_ms,
        )

    @router.post("/v1/sources/upload", status_code=201)
    async def post_upload(
        request: Request,
        file: Annotated[UploadFile, File(..., json_schema_extra={"format": "binary"})],
        title: str = Form(...),
        language: str = Form("pt"),
        permission_basis: str = Form("user_confirmed"),
        permission_confirmed: bool = Form(False),
    ) -> Any:
        if not permission_confirmed:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Confirmação explícita de permissão é obrigatória para upload.",
                status_code=422,
            )

        clean_title = title.strip()
        if not clean_title:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "O campo title não pode ser vazio.",
                status_code=422,
            )

        _, ext = validate_filename_and_extension(file.filename)
        tmp_path, sha256, byte_size, head = await stream_upload_to_tempfile(
            file, max_bytes=max_upload_bytes
        )
        try:
            if byte_size == 0:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Arquivo enviado está vazio.",
                    status_code=422,
                )

            is_subtitle = ext in SUBTITLE_EXTENSIONS
            parsed_segments = None
            if is_subtitle:
                data = tmp_path.read_bytes()
                mime = validate_magic_bytes(data, ext)
            else:
                mime = validate_magic_bytes(head, ext)

            with db.connect() as conn:
                dup_row = conn.execute(
                    """
                    SELECT ma.source_id
                    FROM media_assets ma
                    JOIN sources s ON s.id = ma.source_id
                    WHERE ma.sha256 = ? AND s.deleted_at IS NULL
                    LIMIT 1
                    """,
                    (sha256,),
                ).fetchone()
            if dup_row is not None:
                req_id = getattr(request.state, "request_id", "req_unknown")
                return JSONResponse(
                    status_code=409,
                    content={
                        "error": {
                            "code": ErrorCode.CONFLICT,
                            "message": "Arquivo duplicado já cadastrado para outra fonte ativa.",
                            "retryable": False,
                            "request_id": req_id,
                        },
                        "existing_source_id": dup_row["source_id"],
                    },
                    headers={"X-Request-Id": req_id},
                )

            if is_subtitle:
                try:
                    text = data.decode("utf-8")
                except UnicodeDecodeError as exc:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Legenda deve estar codificada em UTF-8 válido.",
                        status_code=422,
                    ) from exc
                parsed_segments = parse_subtitles(text, ext)

            stored_sha, safe_rel_path = _store_tempfile_in_blobs(blobs, tmp_path, sha256, ext)
        finally:
            tmp_path.unlink(missing_ok=True)
        source_id = new_uuid()
        media_asset_id = new_uuid()
        created_at = utc_now_iso()
        kind = "subtitle" if is_subtitle else "media"
        duration_ms = max(s.end_ms for s in parsed_segments) if parsed_segments else None

        with db.connect() as conn:
            conn.execute(
                """
                INSERT INTO sources (
                    id, kind, canonical_url, external_id, title, duration_ms,
                    language, permission_basis, created_at, deleted_at
                )
                VALUES (?, ?, NULL, NULL, ?, ?, ?, ?, ?, NULL)
                """,
                (
                    source_id,
                    kind,
                    clean_title,
                    duration_ms,
                    language,
                    permission_basis,
                    created_at,
                ),
            )
            conn.execute(
                """
                INSERT INTO media_assets (
                    id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, 1, ?)
                """,
                (
                    media_asset_id,
                    source_id,
                    stored_sha,
                    safe_rel_path,
                    mime,
                    byte_size,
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

        if is_subtitle and parsed_segments is not None:
            transcript = persist_subtitle_transcript(
                db=db,
                source_id=source_id,
                segments=parsed_segments,
                language=language,
                method="human_caption",
                model_name="subtitle-parser",
            )
            return {
                "source_id": source_id,
                "media_asset_id": media_asset_id,
                "transcript_id": transcript["transcript_id"],
                "segment_count": transcript["segment_count"],
                "sha256": stored_sha,
                "bytes": byte_size,
                "mime": mime,
                "asr_required": False,
                "asr_skipped": True,
                "duration_ms": duration_ms,
            }

        return {
            "source_id": source_id,
            "media_asset_id": media_asset_id,
            "sha256": stored_sha,
            "bytes": byte_size,
            "mime": mime,
            "asr_required": True,
        }

    @router.get("/v1/sources/{source_id}/transcripts")
    def get_source_transcripts(source_id: str) -> dict[str, Any]:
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
            rows = conn.execute(
                """
                SELECT
                    t.id, t.source_id, t.method, t.model_name, t.model_version,
                    t.language, t.content_hash, t.duration_ms, t.quality_flags_json,
                    t.created_at,
                    (SELECT COUNT(*) FROM segments s WHERE s.transcript_id = t.id) AS segment_count
                FROM transcripts t
                WHERE t.source_id = ?
                ORDER BY t.created_at DESC
                """,
                (source_id,),
            ).fetchall()
        return {"items": [dict(row) for row in rows]}

    @router.get("/v1/transcripts/{transcript_id}/segments")
    def get_transcript_segments(
        transcript_id: str,
        limit: int = Query(default=50, ge=1, le=500),
        cursor: str | None = Query(default=None),
        from_ms: int | None = Query(default=None, ge=0),
        to_ms: int | None = Query(default=None, ge=0),
        q: str | None = Query(default=None),
    ) -> dict[str, Any]:
        with db.connect() as conn:
            tr_row = conn.execute(
                """
                SELECT t.id
                FROM transcripts t
                JOIN sources s ON s.id = t.source_id
                WHERE t.id = ? AND s.deleted_at IS NULL
                """,
                (transcript_id,),
            ).fetchone()
            if tr_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Transcrição não encontrada.",
                    status_code=404,
                )

            clauses = ["transcript_id = ?"]
            params: list[Any] = [transcript_id]

            if cursor is not None:
                try:
                    cursor_ord = int(cursor)
                except ValueError as exc:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Cursor inválido; esperado ordinal inteiro.",
                        status_code=422,
                    ) from exc
                clauses.append("ordinal > ?")
                params.append(cursor_ord)

            if from_ms is not None:
                clauses.append("end_ms >= ?")
                params.append(from_ms)
            if to_ms is not None:
                clauses.append("start_ms <= ?")
                params.append(to_ms)
            if q:
                clauses.append("text LIKE ?")
                params.append(f"%{q}%")

            where_sql = " AND ".join(clauses)
            params.append(limit + 1)
            rows = conn.execute(
                f"""
                SELECT id, transcript_id, ordinal, start_ms, end_ms, text, speaker
                FROM segments
                WHERE {where_sql}
                ORDER BY ordinal ASC
                LIMIT ?
                """,
                params,
            ).fetchall()

        items = [dict(row) for row in rows[:limit]]
        next_cursor = str(items[-1]["ordinal"]) if len(rows) > limit and items else None
        return {"items": items, "next_cursor": next_cursor}

    return router
