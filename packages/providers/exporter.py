"""Serviço de exportação segura MD/TXT/JSON/SRT do Destilador (AC-12)."""

from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
from pathlib import Path
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.proof import derive_precision, format_ms_range
from packages.storage.db import Database

SUPPORTED_EXPORT_FORMATS: tuple[str, ...] = ("md", "txt", "json", "srt")

_MEDIA_TYPES: dict[str, str] = {
    "md": "text/markdown; charset=utf-8",
    "txt": "text/plain; charset=utf-8",
    "json": "application/json; charset=utf-8",
    "srt": "application/x-subrip; charset=utf-8",
}

_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$")
_MD_IMAGE_RE = re.compile(r"!\s*\[([^\]]*)\]\(([^)]*)\)")
_MD_UNSAFE_LINK_RE = re.compile(
    r"\[([^\]]*)\]\(\s*(?:javascript|data|vbscript|file)\s*:([^)]*)\)",
    re.IGNORECASE,
)
_UNSAFE_SCHEME_RE = re.compile(r"\b(javascript|data|vbscript|file)\s*:", re.IGNORECASE)
_HTTP_URL_RE = re.compile(r"^https?://[^\s<>\[\]()`\\!]+$", re.IGNORECASE)


def _sanitize_markdown_text(text: str, *, collapse_newlines: bool = False) -> str:
    """Escapa HTML e sintaxe de links/imagens Markdown em todo texto não confiável."""
    escaped = (
        text.replace("\\", "\\\\")
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("[", "\\[")
        .replace("]", "\\]")
        .replace("!", "\\!")
        .replace("(", "\\(")
        .replace(")", "\\)")
    )
    if collapse_newlines:
        escaped = re.sub(r"[\r\n]+", " ", escaped).strip()
        if escaped.startswith("#"):
            escaped = "\\" + escaped
    return escaped


def _render_canonical_url_md(url: str) -> str:
    cleaned = url.strip()
    if _HTTP_URL_RE.match(cleaned) and "(" not in cleaned and ")" not in cleaned:
        return f"[{cleaned}]({cleaned})"
    safe = _sanitize_markdown_text(cleaned, collapse_newlines=True).replace("`", "\\`")
    return f"`{safe}`"


def _format_srt_timestamp(ms: int) -> str:
    """Formata milissegundos para padrão SRT `HH:MM:SS,mmm`."""
    safe_ms = max(0, int(ms))
    hours, rem = divmod(safe_ms, 3_600_000)
    minutes, rem = divmod(rem, 60_000)
    seconds, millis = divmod(rem, 1_000)
    return f"{hours:02d}:{minutes:02d}:{seconds:02d},{millis:03d}"


def _derive_subtitle_origin(transcript_method: str | None) -> str | None:
    """Distingue legenda fornecida (`provided_subtitle`) de ASR gerado (`generated_asr`)."""
    if not transcript_method:
        return None
    if transcript_method in ("human_caption", "auto_caption"):
        return "provided_subtitle"
    if transcript_method == "asr":
        return "generated_asr"
    return None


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


def _load_export_bundle(
    db: Database,
    *,
    source_id: str | None,
    scope_source_ids: list[str] | None,
    include_transcript: bool,
    include_insights: bool,
    require_transcript: bool,
) -> list[dict[str, Any]]:
    with db.connect() as conn:
        if source_id is not None:
            src_rows = conn.execute(
                """
                SELECT id, kind, canonical_url, external_id, title,
                       duration_ms, language, permission_basis, created_at
                FROM sources
                WHERE id = ? AND deleted_at IS NULL
                """,
                (source_id,),
            ).fetchall()
            if not src_rows:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Fonte não encontrada.",
                    status_code=404,
                )
        elif scope_source_ids is not None:
            deduped = list(dict.fromkeys(s.strip() for s in scope_source_ids if s and s.strip()))
            if not deduped:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Escopo de exportação vazio.",
                    status_code=422,
                )
            placeholders = ",".join("?" for _ in deduped)
            src_rows = conn.execute(
                f"""
                SELECT id, kind, canonical_url, external_id, title,
                       duration_ms, language, permission_basis, created_at
                FROM sources
                WHERE id IN ({placeholders}) AND deleted_at IS NULL
                ORDER BY created_at ASC
                """,
                deduped,
            ).fetchall()
            if len(src_rows) != len(deduped):
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Uma ou mais fontes não foram encontradas ou foram excluídas.",
                    status_code=404,
                )
        else:
            src_rows = conn.execute(
                """
                SELECT id, kind, canonical_url, external_id, title,
                       duration_ms, language, permission_basis, created_at
                FROM sources
                WHERE deleted_at IS NULL
                ORDER BY created_at ASC
                """
            ).fetchall()
            if not src_rows:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Nenhuma fonte ativa encontrada para exportação.",
                    status_code=404,
                )

        bundle: list[dict[str, Any]] = []
        for src in src_rows:
            sid = str(src["id"])
            t_row = conn.execute(
                """
                SELECT id, method, model_name, model_version, language,
                       content_hash, duration_ms, created_at
                FROM transcripts
                WHERE source_id = ?
                ORDER BY created_at DESC
                LIMIT 1
                """,
                (sid,),
            ).fetchone()

            transcript_info: dict[str, Any] | None = None
            segments: list[dict[str, Any]] = []
            subtitle_origin: str | None = None

            if t_row is not None:
                subtitle_origin = _derive_subtitle_origin(str(t_row["method"]))
                transcript_info = {
                    "id": str(t_row["id"]),
                    "method": str(t_row["method"]),
                    "subtitle_origin": subtitle_origin,
                    "language": str(t_row["language"]),
                    "model_name": t_row["model_name"],
                    "model_version": t_row["model_version"],
                    "duration_ms": t_row["duration_ms"],
                }
                if include_transcript or require_transcript:
                    seg_rows = conn.execute(
                        """
                        SELECT id, ordinal, start_ms, end_ms, text, speaker, word_times_json
                        FROM segments
                        WHERE transcript_id = ?
                        ORDER BY ordinal ASC, start_ms ASC
                        """,
                        (t_row["id"],),
                    ).fetchall()
                    for seg in seg_rows:
                        start_ms = int(seg["start_ms"])
                        end_ms = int(seg["end_ms"])
                        segments.append(
                            {
                                "segment_id": str(seg["id"]),
                                "ordinal": int(seg["ordinal"]),
                                "start_ms": start_ms,
                                "end_ms": end_ms,
                                "formatted_range": format_ms_range(start_ms, end_ms),
                                "text": str(seg["text"]).strip(),
                                "speaker": seg["speaker"],
                                "timestamp_precision": str(
                                    derive_precision(
                                        str(t_row["method"]),
                                        _has_word_times(seg["word_times_json"]),
                                    )
                                ),
                            }
                        )

            insights: list[dict[str, Any]] = []
            if include_insights:
                ins_rows = conn.execute(
                    """
                    SELECT
                        i.id,
                        i.title,
                        i.claim,
                        i.kind,
                        i.support_kind,
                        i.relevance,
                        i.created_at,
                        l.key AS lens_key,
                        l.title AS lens_title
                    FROM insights i
                    JOIN runs r ON r.id = i.run_id
                    JOIN lenses l ON l.id = r.lens_id
                    WHERE r.source_id = ? AND i.status = 'valid'
                    ORDER BY i.relevance DESC, i.created_at ASC
                    """,
                    (sid,),
                ).fetchall()

                for ins in ins_rows:
                    ev_rows = conn.execute(
                        """
                        SELECT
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
                        (ins["id"],),
                    ).fetchall()
                    evidences = []
                    for ev in ev_rows:
                        start_ms = int(ev["start_ms"])
                        end_ms = int(ev["end_ms"])
                        evidences.append(
                            {
                                "source_id": str(ev["source_id"]),
                                "segment_id": str(ev["segment_id"]),
                                "start_ms": start_ms,
                                "end_ms": end_ms,
                                "formatted_range": format_ms_range(start_ms, end_ms),
                                "quote": str(ev["quote"] or ev["segment_text"]).strip(),
                                "timestamp_precision": str(
                                    derive_precision(
                                        str(ev["transcript_method"]),
                                        _has_word_times(ev["word_times_json"]),
                                    )
                                ),
                            }
                        )
                    insights.append(
                        {
                            "id": str(ins["id"]),
                            "title": str(ins["title"]),
                            "claim": str(ins["claim"]),
                            "kind": str(ins["kind"]),
                            "support_kind": str(ins["support_kind"]),
                            "relevance": int(ins["relevance"]),
                            "lens_key": str(ins["lens_key"]),
                            "lens_title": str(ins["lens_title"]),
                            "references": evidences,
                        }
                    )

            bundle.append(
                {
                    "source": {
                        "id": sid,
                        "kind": str(src["kind"]),
                        "canonical_url": src["canonical_url"],
                        "title": str(src["title"]),
                        "duration_ms": src["duration_ms"],
                        "language": str(src["language"]),
                        "permission_basis": str(src["permission_basis"]),
                        "created_at": str(src["created_at"]),
                    },
                    "transcript": transcript_info,
                    "subtitle_origin": subtitle_origin,
                    "segments": segments if (include_transcript or require_transcript) else [],
                    "insights": insights,
                }
            )

    return bundle


def _render_markdown(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
) -> str:
    lines: list[str] = ["# Exportação Destilador", ""]
    for entry in bundle:
        src = entry["source"]
        title = _sanitize_markdown_text(src["title"], collapse_newlines=True)
        lines.append(f"## {title}")
        lines.append("")
        lines.append(f"- **source_id**: `{src['id']}`")
        safe_kind = _sanitize_markdown_text(src["kind"], collapse_newlines=True)
        safe_lang = _sanitize_markdown_text(src["language"], collapse_newlines=True)
        lines.append(f"- **origem**: `{safe_kind}`")
        lines.append(f"- **idioma**: `{safe_lang}`")
        if src["canonical_url"]:
            lines.append(f"- **url**: {_render_canonical_url_md(src['canonical_url'])}")
        if entry["subtitle_origin"]:
            lines.append(f"- **subtitle_origin**: `{entry['subtitle_origin']}`")
        lines.append("")

        if include_insights:
            lines.append("### Insights")
            lines.append("")
            if not entry["insights"]:
                lines.append("Nenhum insight válido registrado para esta fonte.")
                lines.append("")
            for ins in entry["insights"]:
                ins_title = _sanitize_markdown_text(ins["title"], collapse_newlines=True)
                ins_claim = _sanitize_markdown_text(ins["claim"], collapse_newlines=True)
                lines.append(f"#### {ins_title}")
                lines.append("")
                lines.append(ins_claim)
                lines.append("")
                for ref in ins["references"]:
                    quote = _sanitize_markdown_text(ref["quote"])
                    if include_timestamps:
                        lines.append(
                            f'- [{ref["formatted_range"]}] '
                            f'`source_id={ref["source_id"]}` '
                            f'`segment_id={ref["segment_id"]}` '
                            f'(`{ref["start_ms"]}-{ref["end_ms"]}ms`): "{quote}"'
                        )
                    else:
                        lines.append(
                            f'- `source_id={ref["source_id"]}` '
                            f'`segment_id={ref["segment_id"]}`: "{quote}"'
                        )
                lines.append("")

        if include_transcript:
            lines.append("### Transcrição")
            lines.append("")
            for seg in entry["segments"]:
                seg_text = _sanitize_markdown_text(seg["text"])
                if include_timestamps:
                    lines.append(
                        f'- [{seg["formatted_range"]}] `{seg["segment_id"]}`: {seg_text}'
                    )
                else:
                    lines.append(f'- `{seg["segment_id"]}`: {seg_text}')
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _render_txt(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
) -> str:
    lines: list[str] = ["EXPORTACAO DESTILADOR", "=" * 40, ""]
    for entry in bundle:
        src = entry["source"]
        lines.append(f"Fonte: {src['title']}")
        lines.append(f"source_id: {src['id']}")
        lines.append(f"origem: {src['kind']}")
        lines.append(f"idioma: {src['language']}")
        if src["canonical_url"]:
            lines.append(f"url: {src['canonical_url']}")
        if entry["subtitle_origin"]:
            lines.append(f"subtitle_origin: {entry['subtitle_origin']}")
        lines.append("")

        if include_insights:
            lines.append("INSIGHTS")
            lines.append("-" * 20)
            if not entry["insights"]:
                lines.append("Nenhum insight válido.")
            for ins in entry["insights"]:
                lines.append(f"* {ins['title']}: {ins['claim']}")
                for ref in ins["references"]:
                    if include_timestamps:
                        lines.append(
                            f"  [{ref['formatted_range']}] "
                            f"source_id={ref['source_id']} segment_id={ref['segment_id']} "
                            f"({ref['start_ms']}-{ref['end_ms']}ms): {ref['quote']}"
                        )
                    else:
                        lines.append(
                            f"  source_id={ref['source_id']} segment_id={ref['segment_id']}: "
                            f"{ref['quote']}"
                        )
            lines.append("")

        if include_transcript:
            lines.append("TRANSCRICAO")
            lines.append("-" * 20)
            for seg in entry["segments"]:
                if include_timestamps:
                    lines.append(
                        f"[{seg['formatted_range']}] {seg['segment_id']}: {seg['text']}"
                    )
                else:
                    lines.append(f"{seg['segment_id']}: {seg['text']}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _strip_timestamps(item: dict[str, Any]) -> dict[str, Any]:
    return {
        k: v
        for k, v in item.items()
        if k not in ("start_ms", "end_ms", "formatted_range")
    }


def _render_json(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    exported_at: str,
) -> str:
    sources_out: list[dict[str, Any]] = []
    for entry in bundle:
        item: dict[str, Any] = {
            "source": entry["source"],
            "subtitle_origin": entry["subtitle_origin"],
            "include_transcript": include_transcript,
            "include_timestamps": include_timestamps,
        }
        if include_insights:
            if include_timestamps:
                item["insights"] = entry["insights"]
            else:
                item["insights"] = [
                    {
                        **ins,
                        "references": [_strip_timestamps(ref) for ref in ins["references"]],
                    }
                    for ins in entry["insights"]
                ]
        if include_transcript:
            segments_out = (
                entry["segments"]
                if include_timestamps
                else [_strip_timestamps(seg) for seg in entry["segments"]]
            )
            item["transcript"] = {
                "meta": entry["transcript"],
                "segments": segments_out,
            }
        sources_out.append(item)

    payload = {
        "schema_version": "1.0",
        "exported_at": exported_at,
        "include_transcript": include_transcript,
        "include_timestamps": include_timestamps,
        "sources": sources_out,
    }
    return json.dumps(payload, ensure_ascii=False, indent=2) + "\n"


def _render_srt(bundle: list[dict[str, Any]]) -> str:
    all_segments: list[dict[str, Any]] = []
    for entry in bundle:
        all_segments.extend(entry["segments"])

    if not all_segments:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Transcrição indisponível para exportação em formato SRT.",
            status_code=422,
        )

    blocks: list[str] = []
    for idx, seg in enumerate(all_segments, start=1):
        start_ts = _format_srt_timestamp(seg["start_ms"])
        end_ts = _format_srt_timestamp(seg["end_ms"])
        blocks.append(f"{idx}\n{start_ts} --> {end_ts}\n{seg['text']}\n")
    return "\n".join(blocks)


def _atomic_write_utf8(target_path: Path, content: str) -> tuple[str, int]:
    """Grava arquivo UTF-8 atomicamente e retorna `(sha256, bytes)`."""
    content_bytes = content.encode("utf-8")
    digest = hashlib.sha256(content_bytes).hexdigest()
    target_path.parent.mkdir(parents=True, exist_ok=True)

    fd, tmp_name = tempfile.mkstemp(dir=str(target_path.parent), suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(content_bytes)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, target_path)
    except Exception:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
        raise

    return digest, len(content_bytes)


def _resolve_overall_subtitle_origin(bundle: list[dict[str, Any]]) -> str | None:
    origins = {entry["subtitle_origin"] for entry in bundle if entry["subtitle_origin"]}
    if not origins:
        return None
    if len(origins) == 1:
        return next(iter(origins))
    return "mixed"


def create_export(
    db: Database,
    exports_dir: Path,
    *,
    source_id: str | None = None,
    scope_source_ids: list[str] | None = None,
    fmt: str = "md",
    include_transcript: bool = False,
    include_timestamps: bool = True,
    include_insights: bool = True,
) -> dict[str, Any]:
    """Gera exportação UTF-8 segura (`md`/`txt`/`json`/`srt`) e persiste metadados (AC-12)."""
    normalized_fmt = fmt.strip().lower() if isinstance(fmt, str) else ""
    if normalized_fmt not in SUPPORTED_EXPORT_FORMATS:
        supported = ", ".join(SUPPORTED_EXPORT_FORMATS)
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Formato de exportação inválido '{fmt}'. Use um de: {supported}.",
            status_code=422,
        )

    require_transcript = normalized_fmt == "srt"
    bundle = _load_export_bundle(
        db,
        source_id=source_id,
        scope_source_ids=scope_source_ids,
        include_transcript=include_transcript,
        include_insights=include_insights,
        require_transcript=require_transcript,
    )

    exported_at = utc_now_iso()
    if normalized_fmt == "md":
        content = _render_markdown(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
        )
    elif normalized_fmt == "txt":
        content = _render_txt(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
        )
    elif normalized_fmt == "json":
        content = _render_json(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            exported_at=exported_at,
        )
    else:
        content = _render_srt(bundle)

    export_id = new_uuid()
    safe_rel_name = f"{export_id}.{normalized_fmt}"
    resolved_exports_dir = Path(exports_dir).resolve()
    target_path = resolved_exports_dir / safe_rel_name

    content_hash, byte_count = _atomic_write_utf8(target_path, content)
    subtitle_origin = _resolve_overall_subtitle_origin(bundle)
    db_source_id = source_id if source_id is not None else (
        bundle[0]["source"]["id"] if len(bundle) == 1 else None
    )

    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO exports (id, source_id, format, content_hash, safe_path, exported_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (export_id, db_source_id, normalized_fmt, content_hash, safe_rel_name, exported_at),
        )

    return {
        "export_id": export_id,
        "source_id": db_source_id,
        "format": normalized_fmt,
        "content_hash": content_hash,
        "bytes": byte_count,
        "include_transcript": include_transcript,
        "subtitle_origin": subtitle_origin,
        "exported_at": exported_at,
    }


def resolve_export_file(
    db: Database,
    exports_dir: Path,
    export_id: str,
) -> tuple[Path, str, str]:
    """Resolve arquivo de exportação com proteção anti-traversal."""
    if not isinstance(export_id, str) or not _SAFE_ID_RE.match(export_id):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Identificador de exportação inválido.",
            status_code=400,
        )

    with db.connect() as conn:
        row = conn.execute(
            "SELECT id, format, safe_path FROM exports WHERE id = ?",
            (export_id,),
        ).fetchone()

    if row is None:
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            "Exportação não encontrada.",
            status_code=404,
        )

    fmt = str(row["format"]).lower()
    safe_path = str(row["safe_path"])
    if (
        not safe_path
        or ".." in safe_path
        or "/" in safe_path
        or "\\" in safe_path
        or ":" in safe_path
    ):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Caminho de exportação inválido.",
            status_code=400,
        )

    root_dir = Path(exports_dir).resolve()
    resolved_file = (root_dir / safe_path).resolve()
    if resolved_file.parent != root_dir or not resolved_file.is_file():
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            "Arquivo de exportação indisponível.",
            status_code=404,
        )

    safe_filename = f"destilador-{export_id}.{fmt}"
    media_type = _MEDIA_TYPES.get(fmt, "application/octet-stream")
    return resolved_file, safe_filename, media_type
