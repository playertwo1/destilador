"""CLI do worker local do Destilador (F1 / PR-03)."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sqlite3
import sys
import threading
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.version import API_VERSION, APP_VERSION
from packages.providers.asr import (
    AsrBackend,
    AsrSegment,
    FasterWhisperBackend,
    MockAsrBackend,
    transcribe_media_windowed,
)
from packages.providers.chunking import chunk_segments, persist_chunks
from packages.providers.llm import (
    DEFAULT_OLLAMA_BASE_URL,
    DEFAULT_OLLAMA_MODEL,
    LlmAdapter,
    MockLlmAdapter,
    OllamaLlmAdapter,
)
from packages.providers.media_validator import SUBTITLE_EXTENSIONS, validate_magic_bytes
from packages.providers.provider_resolver import (
    build_llm_adapter_for_profile,
    resolve_model_profile,
)
from packages.providers.subtitles import parse_subtitles, persist_subtitle_transcript
from packages.providers.url_rss import (
    make_cached_resolver,
    parse_rss_enclosures,
    safe_fetch_with_redirects,
    safe_stream_to_tempfile,
)
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.jobs import PIPELINE_STAGES, JobRepository
from packages.storage.repositories import SettingsRepository
from services.api.config import ApiConfig
from services.worker.engine import StageContext, StageHandler, WorkerEngine
from services.worker.extractor import extract_lenses_for_transcript

MAX_RSS_FEED_BYTES = 5 * 1024 * 1024
MAX_MEDIA_DOWNLOAD_BYTES = 2 * 1024 * 1024 * 1024
MEDIA_DOWNLOAD_TIMEOUT_S = 60.0
DEFAULT_MAX_RSS_EPISODES = 10
MAX_RSS_EPISODES = 50
_DEFAULT_SAFE_FETCH = safe_fetch_with_redirects
_DEFAULT_PARSE_RSS = parse_rss_enclosures


def _build_asr_backend() -> AsrBackend:
    """Instancia backend ASR conforme `DESTILADOR_ASR_BACKEND` (`faster_whisper` ou `mock`)."""
    backend_name = os.environ.get("DESTILADOR_ASR_BACKEND", "faster_whisper").strip().lower()
    if backend_name == "mock":
        return MockAsrBackend(
            default_segments=[
                AsrSegment(
                    start_ms=0,
                    end_ms=5_000,
                    text="Transcrição mock determinística para validação do pipeline local.",
                )
            ]
        )
    if backend_name in ("faster_whisper", "faster-whisper", "whisper", ""):
        return FasterWhisperBackend(
            model_size=os.environ.get("DESTILADOR_ASR_MODEL", "small"),
        )
    raise DestiladorError(
        ErrorCode.VALIDATION_ERROR,
        f"Backend ASR não suportado: {backend_name}.",
        status_code=400,
    )


def _build_llm_adapter(
    db: Database | None = None,
    params: dict[str, Any] | None = None,
) -> LlmAdapter:
    """Instancia adaptador LLM via resolvedor compartilhado (perfil do job, app_settings ou env)."""
    if db is not None:
        return build_llm_adapter_for_profile(db, params)
    provider = os.environ.get("DESTILADOR_LLM_PROVIDER", "ollama").strip().lower()
    if provider == "mock":
        return MockLlmAdapter(
            mode="valid",
            model_name=os.environ.get("DESTILADOR_LLM_MODEL", "mock-lenses-v1"),
        )
    if provider in ("ollama", "local", "local_ollama", "local_default", ""):
        return OllamaLlmAdapter(
            base_url=os.environ.get("DESTILADOR_OLLAMA_BASE_URL", DEFAULT_OLLAMA_BASE_URL),
            model_name=os.environ.get("DESTILADOR_OLLAMA_MODEL", DEFAULT_OLLAMA_MODEL),
        )
    raise DestiladorError(
        ErrorCode.VALIDATION_ERROR,
        f"Provedor LLM não suportado: {provider}.",
        status_code=400,
    )


_DEFAULT_BUILD_LLM_ADAPTER = _build_llm_adapter


def _rss_episode_idempotency_key(
    parent_job_id: str,
    ep_url: str,
    ep_guid: str | None,
) -> str:
    """Deriva chave de idempotência estável por identidade do episódio (GUID ou enclosure_url)."""
    identity = f"guid:{ep_guid.strip()}" if ep_guid and ep_guid.strip() else f"url:{ep_url.strip()}"
    episode_hash = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]
    return f"rss-ep:{parent_job_id}:{episode_hash}"


def _resolve_lens_keys(db: Database, params: dict[str, Any]) -> list[str]:
    raw_keys = params.get("lens_keys") or params.get("lens_ids") or params.get("lenses")
    if isinstance(raw_keys, list) and raw_keys:
        resolved: list[str] = []
        with db.connect() as conn:
            for item in raw_keys:
                candidate = str(item).strip()
                if not candidate:
                    continue
                row = conn.execute(
                    "SELECT key FROM lenses WHERE id = ? LIMIT 1",
                    (candidate,),
                ).fetchone()
                resolved.append(str(row["key"]) if row is not None else candidate)
        if resolved:
            return resolved
    single_key = params.get("lens_key") or params.get("lens_id")
    if isinstance(single_key, str) and single_key.strip():
        candidate = single_key.strip()
        with db.connect() as conn:
            row = conn.execute(
                "SELECT key FROM lenses WHERE id = ? LIMIT 1",
                (candidate,),
            ).fetchone()
        return [str(row["key"]) if row is not None else candidate]
    with db.connect() as conn:
        rows = conn.execute(
            "SELECT DISTINCT key FROM lenses WHERE enabled = 1 ORDER BY key ASC"
        ).fetchall()
    if rows:
        return [str(r["key"]) for r in rows]
    return ["technical"]


def _resolve_latest_transcript_id(db: Database, source_id: str) -> str | None:
    with db.connect() as conn:
        row = conn.execute(
            """
            SELECT id
            FROM transcripts
            WHERE source_id = ?
            ORDER BY created_at DESC
            LIMIT 1
            """,
            (source_id,),
        ).fetchone()
    return str(row["id"]) if row is not None else None


def _infer_extension_from_url_or_mime(url: str, mime_type: str | None = None) -> str:
    ext = Path(urlsplit(url).path).suffix.lower()
    if ext:
        return ext
    mime = (mime_type or "").split(";", 1)[0].strip().lower()
    mime_to_ext = {
        "audio/mpeg": ".mp3",
        "audio/mp3": ".mp3",
        "video/mp4": ".mp4",
        "audio/mp4": ".m4a",
        "audio/wav": ".wav",
        "audio/x-wav": ".wav",
        "audio/ogg": ".ogg",
        "video/webm": ".webm",
        "text/vtt": ".vtt",
        "application/x-subrip": ".srt",
    }
    return mime_to_ext.get(mime, "")


def _is_placeholder_youtube_title(current_title: str, video_id: str) -> bool:
    """Retorna True se o título atual for vazio, hostname do YouTube ou `YouTube <video_id>`."""
    cleaned = current_title.strip()
    if not cleaned:
        return True
    if cleaned.lower() == f"youtube {video_id}".lower():
        return True
    from packages.providers.youtube_captions import is_youtube_host

    return is_youtube_host(cleaned)


def _build_ingesting_handler(db: Database, data_dir: Path) -> StageHandler:
    """Valida fonte ativa, baixa URL/RSS autorizada se preciso e verifica mídia/transcrição."""

    def handle_ingesting(ctx: StageContext) -> dict[str, Any]:
        with db.connect() as conn:
            source_row = conn.execute(
                """
                SELECT id, kind, canonical_url, title, language, permission_basis
                FROM sources
                WHERE id = ? AND deleted_at IS NULL
                """,
                (ctx.source_id,),
            ).fetchone()
            if source_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    f"Fonte não encontrada ou excluída: {ctx.source_id}.",
                    status_code=404,
                )
            tr_row = conn.execute(
                "SELECT id FROM transcripts WHERE source_id = ? LIMIT 1",
                (ctx.source_id,),
            ).fetchone()
            asset_row = conn.execute(
                """
                SELECT safe_relative_path
                FROM media_assets
                WHERE source_id = ?
                ORDER BY created_at DESC
                LIMIT 1
                """,
                (ctx.source_id,),
            ).fetchone()

        has_transcript = tr_row is not None
        has_media = False
        blob_store = BlobStore(Path(data_dir) / "blobs")
        if asset_row is not None:
            blob_path = blob_store.get_path(str(asset_row["safe_relative_path"]))
            has_media = blob_path.is_file()

        source_kind = str(source_row["kind"] or "").strip().lower()
        language = str(source_row["language"] or "pt-BR")
        permission_basis = str(source_row["permission_basis"] or "user_confirmed")
        expanded_episode_source_ids: list[str] = []
        enqueued_episode_job_ids: list[str] = []

        if not has_transcript and not has_media and source_kind == "article":
            canonical_url = str(source_row["canonical_url"] or "").strip()
            if not canonical_url:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Fonte de artigo web sem canonical_url para ingestão.",
                    status_code=422,
                )
            from packages.providers.html_article import (
                article_to_snapshot_bytes,
                fetch_and_extract_article,
            )

            article = fetch_and_extract_article(
                canonical_url,
                resolver=make_cached_resolver(),
            )
            snapshot_bytes = article_to_snapshot_bytes(article)
            sha256, safe_rel_path, byte_size = blob_store.put_bytes(snapshot_bytes, ext=".txt")
            created_at = utc_now_iso()
            with db.connect() as conn:
                conn.execute(
                    """
                    INSERT INTO media_assets (
                        id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
                    )
                    VALUES (?, ?, ?, ?, 'text/plain', ?, 1, ?)
                    """,
                    (
                        new_uuid(),
                        ctx.source_id,
                        sha256,
                        safe_rel_path,
                        byte_size,
                        created_at,
                    ),
                )
            persist_subtitle_transcript(
                db=db,
                source_id=ctx.source_id,
                segments=article.segments,
                language=language,
                method="document_extract",
                model_name="html-readability",
            )
            has_media = True
            has_transcript = True

        if not has_transcript and not has_media and source_kind == "youtube":
            canonical_url = str(source_row["canonical_url"] or "").strip()
            if not canonical_url:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Fonte do YouTube sem canonical_url para ingestão.",
                    status_code=422,
                )
            from packages.providers.youtube_captions import (
                fetch_youtube_captions,
                youtube_transcript_to_snapshot_bytes,
            )

            settings = SettingsRepository(db).get_settings()
            raw_prefs = settings.get("youtube_preferred_languages")
            preferred_languages = (
                [str(lang) for lang in raw_prefs if str(lang).strip()]
                if isinstance(raw_prefs, list) and raw_prefs
                else None
            )
            extracted = fetch_youtube_captions(
                canonical_url,
                preferred_languages=preferred_languages,
                resolver=make_cached_resolver(),
            )
            snapshot_bytes = youtube_transcript_to_snapshot_bytes(extracted)
            sha256, safe_rel_path, byte_size = blob_store.put_bytes(snapshot_bytes, ext=".txt")
            created_at = utc_now_iso()
            extracted_title = (extracted.title or "").strip()
            current_title = str(source_row["title"] or "")
            should_backfill_title = bool(extracted_title) and _is_placeholder_youtube_title(
                current_title,
                extracted.video_id,
            )
            with db.write_transaction() as conn:
                conn.execute(
                    """
                    INSERT INTO media_assets (
                        id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
                    )
                    VALUES (?, ?, ?, ?, 'text/plain', ?, 1, ?)
                    """,
                    (
                        new_uuid(),
                        ctx.source_id,
                        sha256,
                        safe_rel_path,
                        byte_size,
                        created_at,
                    ),
                )
                if should_backfill_title:
                    conn.execute(
                        "UPDATE sources SET title = ? WHERE id = ?",
                        (extracted_title, ctx.source_id),
                    )
                    conn.execute(
                        "DELETE FROM search_fts WHERE entity_type = 'source' AND entity_id = ?",
                        (ctx.source_id,),
                    )
                    conn.execute(
                        """
                        INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                        VALUES ('source', ?, ?, ?, '')
                        """,
                        (ctx.source_id, ctx.source_id, extracted_title),
                    )
            persist_subtitle_transcript(
                db=db,
                source_id=ctx.source_id,
                segments=extracted.segments,
                language=extracted.language,
                method=extracted.method,
                model_name="youtube-captions",
            )
            language = extracted.language
            has_media = True
            has_transcript = True

        if not has_transcript and not has_media and source_kind in ("url", "rss"):
            canonical_url = str(source_row["canonical_url"] or "").strip()
            if not canonical_url:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Fonte URL/RSS sem canonical_url para ingestão.",
                    status_code=422,
                )
            enclosure_mime: str | None = None
            cached_resolver = make_cached_resolver()
            download_url = canonical_url
            if source_kind == "rss":
                raw_cap = ctx.params.get("max_episodes", DEFAULT_MAX_RSS_EPISODES)
                try:
                    max_episodes = max(1, min(int(raw_cap), MAX_RSS_EPISODES))
                except (TypeError, ValueError):
                    max_episodes = DEFAULT_MAX_RSS_EPISODES

                _, rss_body, _ = safe_fetch_with_redirects(
                    canonical_url,
                    max_bytes=MAX_RSS_FEED_BYTES,
                )
                if parse_rss_enclosures is _DEFAULT_PARSE_RSS:
                    episodes = parse_rss_enclosures(
                        rss_body,
                        resolver=cached_resolver,
                        max_episodes=max_episodes,
                    )
                else:
                    episodes = parse_rss_enclosures(rss_body)
                if not episodes:
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        "Feed RSS não contém enclosures de mídia válidos.",
                        status_code=422,
                    )
                selected_episodes = episodes[:max_episodes]

                # Expande episódios adicionais (1..N-1) como fontes individuais na fila FIFO
                if len(selected_episodes) > 1:
                    job_repo = JobRepository(db)
                    child_params = {k: v for k, v in ctx.params.items() if k != "max_episodes"}
                    parent_job_id = str(ctx.job["id"])
                    job_kind = str(ctx.job.get("kind") or "distill")
                    seen_child_keys: set[str] = set()
                    for ep_idx, ep in enumerate(selected_episodes[1:], start=1):
                        ep_url = str(ep["enclosure_url"]).strip()
                        ep_guid = str(ep["guid"]).strip() if ep.get("guid") else None
                        if ep_guid == "":
                            ep_guid = None
                        child_key = _rss_episode_idempotency_key(parent_job_id, ep_url, ep_guid)
                        if child_key in seen_child_keys:
                            continue
                        seen_child_keys.add(child_key)

                        ep_title = str(ep.get("title") or "").strip() or f"Episódio {ep_idx + 1}"
                        ep_duration = ep.get("duration_ms")
                        skip_episode = False
                        ep_source_id: str | None = None
                        try:
                            with db.write_transaction() as conn:
                                if ep_guid is not None:
                                    dup_row = conn.execute(
                                        """
                                        SELECT id FROM sources
                                        WHERE deleted_at IS NULL
                                          AND (canonical_url = ? OR external_id = ?)
                                        LIMIT 1
                                        """,
                                        (ep_url, ep_guid),
                                    ).fetchone()
                                else:
                                    dup_row = conn.execute(
                                        """
                                        SELECT id FROM sources
                                        WHERE deleted_at IS NULL AND canonical_url = ?
                                        LIMIT 1
                                        """,
                                        (ep_url,),
                                    ).fetchone()

                                if dup_row is not None:
                                    dup_source_id = str(dup_row["id"])
                                    existing_jobs = conn.execute(
                                        "SELECT id, idempotency_key FROM jobs WHERE source_id = ?",
                                        (dup_source_id,),
                                    ).fetchall()
                                    if existing_jobs and not any(
                                        str(j["idempotency_key"]) == child_key
                                        for j in existing_jobs
                                    ):
                                        skip_episode = True
                                    else:
                                        ep_source_id = dup_source_id
                                else:
                                    ep_source_id = new_uuid()
                                    ep_created_at = utc_now_iso()
                                    conn.execute(
                                        """
                                        INSERT INTO sources (
                                            id, kind, canonical_url, external_id, title,
                                            duration_ms, language, permission_basis,
                                            created_at, deleted_at
                                        )
                                        VALUES (?, 'url', ?, ?, ?, ?, ?, ?, ?, NULL)
                                        """,
                                        (
                                            ep_source_id,
                                            ep_url,
                                            ep_guid,
                                            ep_title,
                                            ep_duration if isinstance(ep_duration, int) else None,
                                            language,
                                            permission_basis,
                                            ep_created_at,
                                        ),
                                    )
                                    conn.execute(
                                        """
                                        INSERT INTO search_fts (
                                            entity_type, entity_id, source_id, title, body
                                        )
                                        VALUES ('source', ?, ?, ?, '')
                                        """,
                                        (ep_source_id, ep_source_id, ep_title),
                                    )
                        except sqlite3.IntegrityError:
                            with db.connect() as conn:
                                if ep_guid is not None:
                                    dup_row = conn.execute(
                                        """
                                        SELECT id FROM sources
                                        WHERE deleted_at IS NULL
                                          AND (canonical_url = ? OR external_id = ?)
                                        LIMIT 1
                                        """,
                                        (ep_url, ep_guid),
                                    ).fetchone()
                                else:
                                    dup_row = conn.execute(
                                        """
                                        SELECT id FROM sources
                                        WHERE deleted_at IS NULL AND canonical_url = ?
                                        LIMIT 1
                                        """,
                                        (ep_url,),
                                    ).fetchone()
                                if dup_row is None:
                                    raise
                                dup_source_id = str(dup_row["id"])
                                existing_jobs = conn.execute(
                                    "SELECT id, idempotency_key FROM jobs WHERE source_id = ?",
                                    (dup_source_id,),
                                ).fetchall()
                                if existing_jobs and not any(
                                    str(j["idempotency_key"]) == child_key for j in existing_jobs
                                ):
                                    skip_episode = True
                                else:
                                    ep_source_id = dup_source_id

                        if skip_episode or ep_source_id is None:
                            continue
                        expanded_episode_source_ids.append(ep_source_id)
                        ep_job, _ = job_repo.enqueue_job(
                            source_id=ep_source_id,
                            kind=job_kind,
                            params=child_params,
                            idempotency_key=child_key,
                            parent_job_id=parent_job_id,
                        )
                        enqueued_episode_job_ids.append(str(ep_job["id"]))

                download_url = str(selected_episodes[0]["enclosure_url"])
                enclosure_mime = selected_episodes[0].get("mime_type")

            tmp_download_path: Path | None = None
            try:
                if safe_fetch_with_redirects is _DEFAULT_SAFE_FETCH:
                    (
                        final_url,
                        tmp_download_path,
                        sha256,
                        byte_size,
                        head_sample,
                        headers,
                    ) = safe_stream_to_tempfile(
                        download_url,
                        resolver=cached_resolver,
                        max_bytes=MAX_MEDIA_DOWNLOAD_BYTES,
                        timeout_s=MEDIA_DOWNLOAD_TIMEOUT_S,
                        temp_dir=blob_store.staging_dir(),
                        heartbeat_cb=ctx.heartbeat,
                    )
                    ext = _infer_extension_from_url_or_mime(
                        final_url,
                        enclosure_mime or headers.get("content-type"),
                    )
                    if ext in SUBTITLE_EXTENSIONS:
                        subtitle_bytes = tmp_download_path.read_bytes()
                        mime = validate_magic_bytes(subtitle_bytes, ext)
                    else:
                        subtitle_bytes = None
                        mime = validate_magic_bytes(head_sample, ext)
                    sha256, safe_rel_path, byte_size = blob_store.promote_staged_file(
                        tmp_download_path,
                        sha256=sha256,
                        ext=ext,
                    )
                    tmp_download_path = None
                else:
                    final_url, body, headers = safe_fetch_with_redirects(
                        download_url,
                        max_bytes=MAX_MEDIA_DOWNLOAD_BYTES,
                    )
                    ext = _infer_extension_from_url_or_mime(
                        final_url,
                        enclosure_mime or headers.get("content-type"),
                    )
                    mime = validate_magic_bytes(body, ext)
                    sha256, safe_rel_path, byte_size = blob_store.put_bytes(body, ext=ext)
                    subtitle_bytes = body if ext in SUBTITLE_EXTENSIONS else None
            finally:
                if tmp_download_path is not None and tmp_download_path.exists():
                    tmp_download_path.unlink(missing_ok=True)

            created_at = utc_now_iso()
            with db.connect() as conn:
                conn.execute(
                    """
                    INSERT INTO media_assets (
                        id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, 1, ?)
                    """,
                    (
                        new_uuid(),
                        ctx.source_id,
                        sha256,
                        safe_rel_path,
                        mime,
                        byte_size,
                        created_at,
                    ),
                )
            has_media = True

            if ext in SUBTITLE_EXTENSIONS and subtitle_bytes is not None:
                segments = parse_subtitles(subtitle_bytes.decode("utf-8"), ext)
                persist_subtitle_transcript(
                    db=db,
                    source_id=ctx.source_id,
                    segments=segments,
                    language=language,
                )
                has_transcript = True

        if not has_transcript and not has_media:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte sem transcrição nem mídia disponível para processamento.",
                status_code=422,
            )

        result: dict[str, Any] = {
            "source_verified": True,
            "has_transcript": has_transcript,
            "has_media": has_media,
            "language": language,
        }
        if expanded_episode_source_ids:
            result["expanded_episode_source_ids"] = expanded_episode_source_ids
            result["enqueued_episode_job_ids"] = enqueued_episode_job_ids
        return result

    return handle_ingesting


def _build_transcribing_handler(db: Database, data_dir: Path) -> StageHandler:
    """Executa ASR janelado quando não há transcrição válida persistida."""
    job_repo = JobRepository(db)
    cached_asr_key: tuple[Any, ...] | None = None
    cached_asr_backend: AsrBackend | None = None

    def _get_asr_backend() -> AsrBackend:
        nonlocal cached_asr_key, cached_asr_backend
        key = (
            _build_asr_backend,
            os.environ.get("DESTILADOR_ASR_BACKEND", "faster_whisper").strip().lower(),
            os.environ.get("DESTILADOR_ASR_MODEL", "small").strip(),
        )
        if cached_asr_backend is None or cached_asr_key != key:
            cached_asr_backend = _build_asr_backend()
            cached_asr_key = key
        return cached_asr_backend

    def handle_transcribing(ctx: StageContext) -> dict[str, Any]:
        reuse_transcript = bool(ctx.job.get("params", {}).get("reuse_transcript", True))
        if reuse_transcript:
            existing_tid = _resolve_latest_transcript_id(db, ctx.source_id)
            if existing_tid is not None:
                return {
                    "asr_called": False,
                    "transcribing_skipped": True,
                    "transcript_id": existing_tid,
                }

        with db.connect() as conn:
            asset_row = conn.execute(
                """
                SELECT safe_relative_path
                FROM media_assets
                WHERE source_id = ?
                ORDER BY created_at DESC
                LIMIT 1
                """,
                (ctx.source_id,),
            ).fetchone()
            source_row = conn.execute(
                "SELECT language FROM sources WHERE id = ? AND deleted_at IS NULL",
                (ctx.source_id,),
            ).fetchone()

        if asset_row is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Nenhum arquivo de mídia encontrado para transcrição.",
                status_code=422,
            )

        blob_store = BlobStore(Path(data_dir) / "blobs")
        blob_path = blob_store.get_path(str(asset_row["safe_relative_path"]))
        if not blob_path.is_file():
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Arquivo de mídia ausente no armazenamento de blobs.",
                status_code=404,
            )

        language = str(
            ctx.params.get("language")
            or ctx.checkpoint.get("language")
            or (source_row["language"] if source_row is not None else None)
            or "pt-BR"
        )
        prior_window_results: list[tuple[int, list[AsrSegment]]] = []
        stored_windows = job_repo.load_asr_windows(ctx.job_id)
        if stored_windows:
            for _window_index, offset_ms, raw_segments in stored_windows:
                segs = [
                    AsrSegment(
                        start_ms=int(s["start_ms"]),
                        end_ms=int(s["end_ms"]),
                        text=str(s["text"]),
                        speaker=s.get("speaker"),
                        word_times=s.get("word_times"),
                    )
                    for s in raw_segments
                ]
                prior_window_results.append((int(offset_ms), segs))
        else:
            raw_prior = list(ctx.checkpoint.get("asr_window_results") or [])
            for item in raw_prior:
                segs = [
                    AsrSegment(
                        start_ms=int(s["start_ms"]),
                        end_ms=int(s["end_ms"]),
                        text=str(s["text"]),
                        speaker=s.get("speaker"),
                        word_times=s.get("word_times"),
                    )
                    for s in (item.get("segments") or [])
                ]
                prior_window_results.append((int(item["offset_ms"]), segs))
        start_window_index = int(
            ctx.checkpoint.get("asr_next_window_index") or len(prior_window_results)
        )
        transcribing_idx = PIPELINE_STAGES.index("transcribing")

        def _on_window_done(idx: int, offset_ms: int, segs: list[AsrSegment]) -> None:
            serialized_segments = [
                {
                    "start_ms": s.start_ms,
                    "end_ms": s.end_ms,
                    "text": s.text,
                    "speaker": s.speaker,
                    "word_times": s.word_times,
                }
                for s in segs
            ]
            job_repo.save_asr_window(
                ctx.job_id,
                window_index=idx,
                offset_ms=offset_ms,
                segments=serialized_segments,
            )
            ctx.save_checkpoint(
                "transcribing",
                transcribing_idx,
                len(PIPELINE_STAGES),
                {
                    "asr_next_window_index": idx + 1,
                },
            )

        backend = _get_asr_backend()
        result = transcribe_media_windowed(
            db=db,
            source_id=ctx.source_id,
            audio_path=blob_path,
            backend=backend,
            language=language,
            start_window_index=start_window_index,
            prior_window_results=prior_window_results or None,
            on_window_done=_on_window_done,
            reuse_existing=reuse_transcript,
            work_dir=ctx.temp_dir / "asr",
            heartbeat_cb=ctx.heartbeat,
            is_canceled_cb=ctx.is_canceled,
        )
        if result.get("canceled"):
            return {
                "asr_called": False,
                "transcribing_status": "canceled",
                "windows_completed": int(result.get("windows_completed", 0)),
            }
        job_repo.delete_asr_windows(ctx.job_id)
        return {
            "asr_called": not bool(result.get("reused")),
            "transcript_id": str(result["transcript_id"]),
            "segment_count": int(result.get("segment_count", 0)),
        }

    return handle_transcribing


def _build_segmenting_handler(db: Database) -> StageHandler:
    """Agrupa os segmentos da transcrição ativa em chunks semânticos persistidos."""

    def handle_segmenting(ctx: StageContext) -> dict[str, Any]:
        transcript_id = (
            ctx.params.get("transcript_id")
            or ctx.checkpoint.get("transcript_id")
            or _resolve_latest_transcript_id(db, ctx.source_id)
        )
        if not transcript_id:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Transcrição obrigatória não encontrada para segmentação.",
                status_code=422,
            )

        with db.connect() as conn:
            seg_rows = conn.execute(
                """
                SELECT id, transcript_id, ordinal, start_ms, end_ms, text, speaker, word_times_json
                FROM segments
                WHERE transcript_id = ?
                ORDER BY ordinal ASC
                """,
                (str(transcript_id),),
            ).fetchall()

        segments = [dict(r) for r in seg_rows]
        chunks = chunk_segments(segments)
        persisted = persist_chunks(db, str(transcript_id), chunks)
        return {
            "transcript_id": str(transcript_id),
            "chunks_count": len(persisted),
        }

    return handle_segmenting


def _build_extracting_handler(db: Database) -> StageHandler:
    """Handler de `extracting` para jobs `distill` com checkpoint por lente."""
    cached_llm_key: tuple[Any, ...] | None = None
    cached_llm_adapter: LlmAdapter | None = None

    def _get_llm_adapter(params: dict[str, Any]) -> tuple[LlmAdapter, bool]:
        nonlocal cached_llm_key, cached_llm_adapter
        if _build_llm_adapter is not _DEFAULT_BUILD_LLM_ADAPTER:
            return _build_llm_adapter(), False

        raw_profile = params.get("model_profile")
        requested = str(raw_profile) if raw_profile is not None else None
        resolved = resolve_model_profile(db, requested, require_remote_consent=True)
        if resolved.is_remote:
            # Nunca reutiliza cache entre jobs remotos (revalida consentimento a cada execução).
            return _build_llm_adapter(db, params), True

        key = (
            _build_llm_adapter,
            resolved.canonical,
            os.environ.get("DESTILADOR_LLM_MODEL", "mock-lenses-v1").strip(),
            os.environ.get("DESTILADOR_OLLAMA_BASE_URL", DEFAULT_OLLAMA_BASE_URL).strip(),
            os.environ.get("DESTILADOR_OLLAMA_MODEL", DEFAULT_OLLAMA_MODEL).strip(),
        )
        if cached_llm_adapter is None or cached_llm_key != key:
            if cached_llm_adapter is not None:
                close_fn = getattr(cached_llm_adapter, "close", None)
                if callable(close_fn):
                    close_fn()
            cached_llm_adapter = _build_llm_adapter(db, params)
            cached_llm_key = key
        return cached_llm_adapter, False

    def handle_extracting(ctx: StageContext) -> dict[str, Any]:
        transcript_id = (
            ctx.params.get("transcript_id")
            or ctx.checkpoint.get("transcript_id")
            or _resolve_latest_transcript_id(db, ctx.source_id)
        )
        if not transcript_id:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Transcrição obrigatória não encontrada para extração.",
                status_code=422,
            )

        lens_keys = _resolve_lens_keys(db, ctx.params)
        objective = ctx.params.get("objective")
        custom_instructions = ctx.params.get("custom_instructions")
        llm, should_close_llm = _get_llm_adapter(ctx.params)
        completed_lenses: list[str] = list(ctx.checkpoint.get("completed_lenses") or [])
        extracting_idx = PIPELINE_STAGES.index("extracting")

        def _on_lens_done(lens_key: str) -> None:
            if lens_key not in completed_lenses:
                completed_lenses.append(lens_key)
            ctx.save_checkpoint(
                "extracting",
                extracting_idx,
                len(PIPELINE_STAGES),
                {
                    "transcript_id": str(transcript_id),
                    "completed_lenses": list(completed_lenses),
                },
            )

        resume_checkpoint = bool(int(ctx.job.get("attempts") or 1) > 1 or completed_lenses)
        try:
            result = extract_lenses_for_transcript(
                db=db,
                source_id=ctx.source_id,
                transcript_id=str(transcript_id),
                lens_keys=lens_keys,
                llm=llm,
                objective=str(objective) if objective is not None else None,
                custom_instructions=(
                    str(custom_instructions) if custom_instructions is not None else None
                ),
                heartbeat_cb=ctx.heartbeat,
                is_canceled_cb=ctx.is_canceled,
                completed_lenses=completed_lenses,
                on_lens_done=_on_lens_done,
                resume_checkpoint=resume_checkpoint,
            )
        finally:
            if should_close_llm:
                close_fn = getattr(llm, "close", None)
                if callable(close_fn):
                    close_fn()
        if result["status"] == "canceled":
            return {
                "extracting_status": "canceled",
                "valid_insights": result["valid_insights"],
                "rejected_insights": result["rejected_insights"],
                "runs_count": len(result["runs"]),
                "completed_lenses": list(completed_lenses),
            }
        # CONTRATOS.md §2: falha de lente com transcrição salva gera estado final partial.
        if result["status"] in ("partial", "failed"):
            return {
                "final_state": "partial",
                "extracting_status": result["status"],
                "valid_insights": result["valid_insights"],
                "rejected_insights": result["rejected_insights"],
                "runs_count": len(result["runs"]),
                "completed_lenses": list(completed_lenses),
            }
        return {
            "extracting_status": result["status"],
            "valid_insights": result["valid_insights"],
            "rejected_insights": result["rejected_insights"],
            "runs_count": len(result["runs"]),
            "completed_lenses": list(completed_lenses),
        }

    return handle_extracting


def _build_indexing_handler(db: Database) -> StageHandler:
    """Confirma que os registros da fonte estão indexados no FTS5."""

    def handle_indexing(ctx: StageContext) -> dict[str, Any]:
        with db.connect() as conn:
            row = conn.execute(
                "SELECT COUNT(*) AS cnt FROM search_fts WHERE source_id = ?",
                (ctx.source_id,),
            ).fetchone()
        return {"indexed_entries": int(row["cnt"]) if row is not None else 0}

    return handle_indexing


def build_stage_handlers(db: Database, data_dir: Path) -> dict[str, StageHandler]:
    """Monta todos os handlers reais do pipeline do worker."""
    resolved_data_dir = Path(data_dir)
    return {
        "ingesting": _build_ingesting_handler(db, resolved_data_dir),
        "transcribing": _build_transcribing_handler(db, resolved_data_dir),
        "segmenting": _build_segmenting_handler(db),
        "extracting": _build_extracting_handler(db),
        "indexing": _build_indexing_handler(db),
    }


def run_check() -> int:
    """Executa verificação básica do ambiente do worker sem iniciar loop."""
    payload = {
        "worker": "ok",
        "version": APP_VERSION,
        "api_version": API_VERSION,
    }
    print(json.dumps(payload, ensure_ascii=False))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="destilador-worker",
        description="Worker local do Destilador (fila SQLite com lease e checkpoint).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Executa verificação básica e encerra com código 0.",
    )
    parser.add_argument(
        "--once",
        action="store_true",
        help="Processa no máximo um job elegível da fila e encerra.",
    )
    parser.add_argument(
        "--data-dir",
        type=Path,
        default=ApiConfig.from_env().data_dir,
        help="Diretório de dados contendo o banco SQLite (destilador.db).",
    )
    parser.add_argument(
        "--worker-id",
        type=str,
        default="worker-1",
        help="Identificador lógico deste worker.",
    )
    parser.add_argument(
        "--lease-seconds",
        type=int,
        default=30,
        help="Duração do lease em segundos.",
    )
    parser.add_argument(
        "--poll-interval",
        type=float,
        default=0.5,
        help="Intervalo de polling em segundos no loop contínuo.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.check:
        return run_check()

    data_dir = Path(args.data_dir)
    db_path = data_dir / "destilador.db"
    db = Database(db_path)
    db.migrate()
    engine = WorkerEngine(
        db=db,
        stage_handlers=build_stage_handlers(db, data_dir),
        lease_seconds=args.lease_seconds,
    )

    if args.once:
        job = engine.run_once(worker_id=args.worker_id)
        payload = {
            "processed": job is not None,
            "job_id": job["id"] if job else None,
            "state": job["state"] if job else None,
        }
        print(json.dumps(payload, ensure_ascii=False))
        return 0

    stop_event = threading.Event()
    try:
        engine.run_forever(
            worker_id=args.worker_id,
            poll_interval=args.poll_interval,
            stop_event=stop_event,
        )
    except KeyboardInterrupt:
        stop_event.set()
    return 0


if __name__ == "__main__":
    sys.exit(main())
