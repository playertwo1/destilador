"""Rotas FastAPI de ingestão: preflight, upload streaming limitado e leitura de transcrições."""

from __future__ import annotations

from pathlib import Path
from typing import Annotated, Any

import anyio
from fastapi import APIRouter, Depends, File, Form, Query, Request, UploadFile
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.documents import extract_document_segments
from packages.providers.media_validator import (
    DEFAULT_MAX_DURATION_MS,
    DEFAULT_MAX_UPLOAD_BYTES,
    DOCUMENT_EXTENSIONS,
    MAX_TEXT_UPLOAD_BYTES,
    SUBTITLE_EXTENSIONS,
    preflight_check,
    preflight_check_with_canonical,
    stream_upload_to_tempfile,
    validate_filename_and_extension,
    validate_magic_bytes,
)
from packages.providers.subtitles import parse_subtitles, persist_subtitle_transcript
from packages.providers.url_rss import ResolverFn, make_cached_resolver
from packages.storage.blobs import BlobStore
from packages.storage.db import Database

MAX_BATCH_ITEMS = 50


def _auto_title_from_filename(filename: str | None) -> str:
    """Gera um título legível a partir do nome do arquivo quando ausente."""
    if not filename:
        return "Sem título"
    clean_name = Path(filename).name.strip()
    if not clean_name:
        return "Sem título"
    stem = Path(clean_name).stem.replace("_", " ").replace("-", " ").strip()
    return " ".join(stem.split()) if stem else clean_name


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


class BatchPreflightItemRequest(BaseModel):
    """Item individual de verificação prévia em lote."""

    model_config = ConfigDict(extra="forbid")

    kind: str = Field(min_length=1, max_length=32)
    filename: str | None = Field(default=None, max_length=255)
    size_bytes: int | None = Field(default=None, ge=0)
    language: str | None = Field(default=None, min_length=2, max_length=16)
    url: str | None = Field(default=None, max_length=2048)
    max_duration_ms: int = Field(default=DEFAULT_MAX_DURATION_MS, ge=1)


class BatchPreflightRequest(BaseModel):
    """Payload de verificação prévia em lote para até 50 fontes."""

    model_config = ConfigDict(extra="forbid")

    items: list[BatchPreflightItemRequest] = Field(min_length=1, max_length=MAX_BATCH_ITEMS)
    language: str = Field(default="pt-BR", min_length=2, max_length=16)
    permission_confirmed: bool = False


def _finalize_staged_upload_sync(
    *,
    db: Database,
    blobs: BlobStore,
    tmp_path: Path,
    sha256: str,
    byte_size: int,
    head: bytes,
    ext: str,
    clean_title: str,
    language: str,
    permission_basis: str,
) -> tuple[str, dict[str, Any]]:
    """Valida, promove blob em staging e persiste fonte/transcrição fora do event loop."""
    try:
        if byte_size == 0:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Arquivo enviado está vazio.",
                status_code=422,
            )

        is_subtitle = ext in SUBTITLE_EXTENSIONS
        is_document = ext in DOCUMENT_EXTENSIONS
        parsed_segments = None
        if is_subtitle or is_document:
            data = tmp_path.read_bytes()
            mime = validate_magic_bytes(data, ext)
        else:
            data = b""
            mime = validate_magic_bytes(head, ext)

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
        elif is_document:
            parsed_segments = extract_document_segments(data, ext)

        stored_sha, safe_rel_path, byte_size = blobs.promote_staged_file(
            tmp_path,
            sha256=sha256,
            ext=ext,
        )
    finally:
        tmp_path.unlink(missing_ok=True)

    source_id = new_uuid()
    media_asset_id = new_uuid()
    created_at = utc_now_iso()
    kind = "subtitle" if is_subtitle else ("document" if is_document else "media")
    duration_ms = (
        None
        if is_document
        else (max(s.end_ms for s in parsed_segments) if parsed_segments else None)
    )

    with db.write_transaction() as conn:
        dup_row = conn.execute(
            """
            SELECT ma.source_id
            FROM media_assets ma
            JOIN sources s ON s.id = ma.source_id
            WHERE ma.sha256 = ? AND s.deleted_at IS NULL
            LIMIT 1
            """,
            (stored_sha,),
        ).fetchone()
        if dup_row is not None:
            return (
                "duplicate",
                {
                    "existing_source_id": str(dup_row["source_id"]),
                    "sha256": stored_sha,
                    "bytes": byte_size,
                    "mime": mime,
                    "message": "Arquivo duplicado já cadastrado para outra fonte ativa.",
                },
            )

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

    if (is_subtitle or is_document) and parsed_segments is not None:
        transcript = persist_subtitle_transcript(
            db=db,
            source_id=source_id,
            segments=parsed_segments,
            language=language,
            method="human_caption" if is_subtitle else "document_extract",
            model_name="subtitle-parser" if is_subtitle else "document-parser",
        )
        return (
            "created",
            {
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
            },
        )

    return (
        "created",
        {
            "source_id": source_id,
            "media_asset_id": media_asset_id,
            "sha256": stored_sha,
            "bytes": byte_size,
            "mime": mime,
            "asr_required": True,
        },
    )


async def _ingest_single_upload_file(
    *,
    db: Database,
    blobs: BlobStore,
    file: UploadFile,
    clean_title: str,
    language: str,
    permission_basis: str,
    max_upload_bytes: int,
) -> tuple[str, dict[str, Any]]:
    """Processa um único UploadFile e retorna `('created'|'duplicate', payload)`."""
    _, ext = validate_filename_and_extension(file.filename)
    if ext in SUBTITLE_EXTENSIONS or ext in DOCUMENT_EXTENSIONS:
        max_upload_bytes = min(max_upload_bytes, MAX_TEXT_UPLOAD_BYTES)
    tmp_path, sha256, byte_size, head = await stream_upload_to_tempfile(
        file,
        max_bytes=max_upload_bytes,
        temp_dir=blobs.staging_dir(),
    )
    return await anyio.to_thread.run_sync(
        lambda: _finalize_staged_upload_sync(
            db=db,
            blobs=blobs,
            tmp_path=tmp_path,
            sha256=sha256,
            byte_size=byte_size,
            head=head,
            ext=ext,
            clean_title=clean_title,
            language=language,
            permission_basis=permission_basis,
        )
    )


def create_ingest_router(
    db: Database,
    blobs: BlobStore,
    auth_dep: Any,
    max_upload_bytes: int = DEFAULT_MAX_UPLOAD_BYTES,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> APIRouter:
    """Cria o router autenticado de preflight, upload (individual e lote) e transcrições."""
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
            resolver=resolver,
            allowed_hosts=allowed_hosts,
        )

    @router.post("/v1/sources/preflight/batch")
    def post_preflight_batch(payload: BatchPreflightRequest) -> dict[str, Any]:
        cached_resolver = make_cached_resolver(resolver)
        evaluated: list[tuple[int, BatchPreflightItemRequest, dict[str, Any], str | None]] = []
        candidate_urls: list[str] = []

        for idx, item in enumerate(payload.items):
            item_lang = (item.language or payload.language).strip()
            result, canonical_url = preflight_check_with_canonical(
                kind=item.kind,
                filename=item.filename,
                size_bytes=item.size_bytes,
                language=item_lang,
                permission_confirmed=payload.permission_confirmed,
                url=item.url,
                max_bytes=max_upload_bytes,
                max_duration_ms=item.max_duration_ms,
                resolver=cached_resolver,
                allowed_hosts=allowed_hosts,
            )
            evaluated.append((idx, item, result, canonical_url))
            if canonical_url is not None:
                candidate_urls.append(canonical_url)

        existing_by_url: dict[str, str] = {}
        unique_urls = list(dict.fromkeys(candidate_urls))
        if unique_urls:
            placeholders = ",".join("?" for _ in unique_urls)
            with db.connect() as conn:
                rows = conn.execute(
                    f"""
                    SELECT canonical_url, id
                    FROM sources
                    WHERE deleted_at IS NULL AND canonical_url IN ({placeholders})
                    """,
                    unique_urls,
                ).fetchall()
            for row in rows:
                url_key = str(row["canonical_url"])
                if url_key not in existing_by_url:
                    existing_by_url[url_key] = str(row["id"])

        items_out: list[dict[str, Any]] = []
        supported_count = 0
        unsupported_count = 0
        duplicate_count = 0
        seen_urls: set[str] = set()
        seen_filenames: set[str] = set()

        for idx, item, result, canonical_url in evaluated:
            duplicate = False
            existing_source_id: str | None = None
            normalized_kind = item.kind.strip().lower()

            if normalized_kind in ("url", "rss", "article", "youtube") or item.url is not None:
                if canonical_url is not None:
                    existing_id = existing_by_url.get(canonical_url)
                    if existing_id is not None:
                        duplicate = True
                        existing_source_id = existing_id
                        result["warnings"].append("Fonte duplicada já cadastrada na biblioteca.")
                    elif canonical_url in seen_urls:
                        duplicate = True
                        result["warnings"].append("URL repetida neste lote.")
                    else:
                        seen_urls.add(canonical_url)
            elif item.filename:
                norm_name = Path(item.filename).name.strip().lower()
                if norm_name and norm_name in seen_filenames:
                    duplicate = True
                    result["warnings"].append("Nome de arquivo repetido neste lote.")
                elif norm_name:
                    seen_filenames.add(norm_name)

            if result["supported"]:
                supported_count += 1
            else:
                unsupported_count += 1
            if duplicate:
                duplicate_count += 1

            items_out.append(
                {
                    "index": idx,
                    "filename": item.filename,
                    "url": item.url,
                    **result,
                    "duplicate": duplicate,
                    "existing_source_id": existing_source_id,
                }
            )

        return {
            "total": len(items_out),
            "supported_count": supported_count,
            "unsupported_count": unsupported_count,
            "duplicate_count": duplicate_count,
            "items": items_out,
        }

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

        status, result = await _ingest_single_upload_file(
            db=db,
            blobs=blobs,
            file=file,
            clean_title=clean_title,
            language=language,
            permission_basis=permission_basis,
            max_upload_bytes=max_upload_bytes,
        )
        if status == "duplicate":
            req_id = getattr(request.state, "request_id", "req_unknown")
            return JSONResponse(
                status_code=409,
                content={
                    "error": {
                        "code": ErrorCode.CONFLICT,
                        "message": result["message"],
                        "retryable": False,
                        "request_id": req_id,
                    },
                    "existing_source_id": result["existing_source_id"],
                },
                headers={"X-Request-Id": req_id},
            )
        return result

    @router.post("/v1/sources/upload/batch", status_code=201)
    async def post_upload_batch(
        files: Annotated[
            list[UploadFile],
            File(
                ...,
                json_schema_extra={
                    "items": {
                        "type": "string",
                        "format": "binary",
                        "contentMediaType": "application/octet-stream",
                    }
                },
            ),
        ],
        titles: Annotated[list[str] | None, Form()] = None,
        language: str = Form("pt"),
        permission_basis: str = Form("user_confirmed"),
        permission_confirmed: bool = Form(False),
    ) -> dict[str, Any]:
        if not permission_confirmed:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Confirmação explícita de permissão é obrigatória para upload.",
                status_code=422,
            )
        if not files or len(files) > MAX_BATCH_ITEMS:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"O lote deve conter entre 1 e {MAX_BATCH_ITEMS} arquivos.",
                status_code=422,
            )

        items_out: list[dict[str, Any]] = []
        created_source_ids: list[str] = []
        created_count = 0
        duplicate_count = 0
        error_count = 0

        for idx, upload_file in enumerate(files):
            raw_title = (
                titles[idx].strip()
                if titles is not None and idx < len(titles) and titles[idx]
                else ""
            )
            clean_title = raw_title or _auto_title_from_filename(upload_file.filename)
            try:
                status, result = await _ingest_single_upload_file(
                    db=db,
                    blobs=blobs,
                    file=upload_file,
                    clean_title=clean_title,
                    language=language,
                    permission_basis=permission_basis,
                    max_upload_bytes=max_upload_bytes,
                )
            except DestiladorError as exc:
                error_count += 1
                items_out.append(
                    {
                        "index": idx,
                        "filename": upload_file.filename,
                        "title": clean_title,
                        "status": "error",
                        "error": {
                            "code": exc.code,
                            "message": exc.message,
                        },
                    }
                )
                continue

            if status == "duplicate":
                duplicate_count += 1
                items_out.append(
                    {
                        "index": idx,
                        "filename": upload_file.filename,
                        "title": clean_title,
                        "status": "duplicate",
                        **result,
                    }
                )
            else:
                created_count += 1
                created_source_ids.append(str(result["source_id"]))
                items_out.append(
                    {
                        "index": idx,
                        "filename": upload_file.filename,
                        "title": clean_title,
                        "status": "created",
                        **result,
                    }
                )

        return {
            "total": len(items_out),
            "created_count": created_count,
            "duplicate_count": duplicate_count,
            "error_count": error_count,
            "source_ids": created_source_ids,
            "items": items_out,
        }

    @router.get("/v1/sources/{source_id}/transcripts")
    def get_source_transcripts(source_id: str) -> dict[str, Any]:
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
            source_kind = str(source_row["kind"] or "").strip().lower()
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
        non_timed_kind = source_kind in ("document", "article")
        items: list[dict[str, Any]] = []
        for row in rows:
            item = dict(row)
            method = str(item.get("method") or "").strip().lower()
            item_is_timed = (not non_timed_kind) and method != "document_extract"
            item["source_kind"] = source_kind
            item["is_timed"] = item_is_timed
            items.append(item)
        is_timed = (not non_timed_kind) and (
            not items or any(bool(item["is_timed"]) for item in items)
        )
        return {
            "source_kind": source_kind,
            "is_timed": is_timed,
            "items": items,
        }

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
