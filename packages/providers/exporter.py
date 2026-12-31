"""Serviço de exportação segura MD/TXT/JSON/SRT/ZIP do Destilador (AC-12)."""

from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import tempfile
import unicodedata
import zipfile
from datetime import datetime
from pathlib import Path
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.domain.proof import derive_precision, format_ms_range, has_word_times
from packages.storage.db import Database, chunked
from packages.storage.repositories import resolve_group_scope

SUPPORTED_EXPORT_FORMATS: tuple[str, ...] = ("md", "txt", "json", "srt", "zip")
SUPPORTED_MARKDOWN_PRESETS: tuple[str, ...] = ("default", "obsidian", "logseq", "minimal")
SUPPORTED_FILENAME_PATTERNS: tuple[str, ...] = ("export_id", "title_slug", "date_title_slug")
EXPORT_ZIP_BATCH_SIZE = 50
_HASH_CHUNK_SIZE = 65_536
_MAX_FILENAME_STEM_LENGTH = 120
_WINDOWS_RESERVED_NAMES: frozenset[str] = frozenset(
    {
        "con",
        "prn",
        "aux",
        "nul",
        *(f"com{i}" for i in range(1, 10)),
        *(f"lpt{i}" for i in range(1, 10)),
    }
)

_MEDIA_TYPES: dict[str, str] = {
    "md": "text/markdown; charset=utf-8",
    "txt": "text/plain; charset=utf-8",
    "json": "application/json; charset=utf-8",
    "srt": "application/x-subrip; charset=utf-8",
    "zip": "application/zip",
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


def _yaml_quote(value: str) -> str:
    """Escapa escalar YAML 1.2 como string com aspas duplas (subset JSON válido em YAML)."""
    return json.dumps(value, ensure_ascii=False)


def _sanitize_frontmatter_url(url: str | None) -> str:
    """Retorna URL HTTP(S) limpa para YAML ou string vazia se ausente ou com esquema inseguro."""
    if not url:
        return ""
    cleaned = url.strip()
    if _HTTP_URL_RE.match(cleaned) and "(" not in cleaned and ")" not in cleaned:
        return cleaned
    return ""


def _sanitize_tag(value: str) -> str:
    """Normaliza um rótulo para tag YAML segura em minúsculas ASCII."""
    normalized = unicodedata.normalize("NFKD", value)
    ascii_only = normalized.encode("ascii", "ignore").decode("ascii").lower()
    slug = re.sub(r"[^a-z0-9_-]+", "-", ascii_only).strip("-_")
    return slug[:64]


def _slugify_title(title: str) -> str:
    """Gera slug ASCII seguro a partir de um título arbitrário."""
    without_ctrl = "".join(ch for ch in title if ord(ch) >= 32 and ord(ch) != 127)
    normalized = unicodedata.normalize("NFKD", without_ctrl)
    ascii_only = normalized.encode("ascii", "ignore").decode("ascii").lower()
    slug = re.sub(r"[^a-z0-9]+", "-", ascii_only).strip("-.")
    return slug


def _clamp_filename_stem(stem: str, fallback_stem: str) -> str:
    """Remove caracteres inseguros/reservados e limita o stem a 120 caracteres."""
    cleaned = "".join(ch for ch in stem if ord(ch) >= 32 and ord(ch) != 127)
    cleaned = re.sub(r'[<>:"/\\|?*\';]+', "-", cleaned)
    cleaned = re.sub(r"\s+", "-", cleaned)
    cleaned = re.sub(r"-{2,}", "-", cleaned)
    cleaned = cleaned.lstrip(".").strip("-.")
    if len(cleaned) > _MAX_FILENAME_STEM_LENGTH:
        cleaned = cleaned[:_MAX_FILENAME_STEM_LENGTH].rstrip("-.")
    if not cleaned or cleaned.lower() in _WINDOWS_RESERVED_NAMES:
        cleaned = fallback_stem[:_MAX_FILENAME_STEM_LENGTH].rstrip("-.")
    return cleaned


def _build_suggested_filename(
    bundle: list[dict[str, Any]],
    *,
    export_id: str,
    fmt: str,
    filename_pattern: str,
    exported_at: str,
    scope_metadata: dict[str, Any] | None = None,
) -> str:
    """Gera nome de arquivo sanitizado conforme o padrão solicitado (<= 120 chars no stem)."""
    default_stem = f"destilador-{export_id}"
    if filename_pattern == "export_id":
        return f"{default_stem}.{fmt}"

    short_id = export_id[:8]
    date_prefix = exported_at[:10] if re.match(r"^\d{4}-\d{2}-\d{2}", exported_at) else "export"

    collection_name = (
        str(scope_metadata["collection_name"]).strip()
        if isinstance(scope_metadata, dict) and scope_metadata.get("collection_name")
        else ""
    )
    if fmt == "zip" and collection_name:
        col_slug = _slugify_title(collection_name)
        if col_slug and col_slug.lower() not in _WINDOWS_RESERVED_NAMES:
            base_stem = f"colecao-{col_slug}"
        else:
            base_stem = f"destilador-{len(bundle)}-fontes-{short_id}"
    elif len(bundle) == 1:
        title_slug = _slugify_title(str(bundle[0]["source"]["title"]))
        if title_slug and title_slug.lower() not in _WINDOWS_RESERVED_NAMES:
            base_stem = title_slug
        else:
            base_stem = f"destilador-{short_id}"
    else:
        base_stem = f"destilador-{len(bundle)}-fontes-{short_id}"

    if filename_pattern == "date_title_slug":
        max_slug = _MAX_FILENAME_STEM_LENGTH - len(date_prefix) - 1
        trimmed_base = base_stem[:max_slug].rstrip("-.")
        if not trimmed_base:
            trimmed_base = f"destilador-{short_id}"[:max_slug].rstrip("-.")
        stem = _clamp_filename_stem(f"{date_prefix}-{trimmed_base}", f"{date_prefix}-{short_id}")
    else:
        stem = _clamp_filename_stem(base_stem, default_stem)

    return f"{stem}.{fmt}"


def _build_zip_entry_filenames(
    bundle: list[dict[str, Any]],
    *,
    filename_pattern: str,
    exported_at: str,
) -> list[str]:
    """Gera nomes `.md` sanitizados e determinísticos para entradas de um arquivo ZIP."""
    date_prefix = exported_at[:10] if re.match(r"^\d{4}-\d{2}-\d{2}", exported_at) else "export"
    used_lower: set[str] = set()
    filenames: list[str] = []

    for index, entry in enumerate(bundle, start=1):
        src = entry["source"]
        src_id = str(src["id"])
        safe_id_stem = _clamp_filename_stem(src_id, f"fonte-{index}")
        short_id = safe_id_stem[:8].rstrip("-.") or f"f{index}"
        fallback_stem = f"destilador-{short_id}"

        if filename_pattern == "export_id":
            stem = _clamp_filename_stem(f"destilador-{safe_id_stem}", fallback_stem)
        else:
            title_slug = _slugify_title(str(src["title"]))
            if title_slug and title_slug.lower() not in _WINDOWS_RESERVED_NAMES:
                base_stem = title_slug
            else:
                base_stem = fallback_stem

            if filename_pattern == "date_title_slug":
                max_slug = _MAX_FILENAME_STEM_LENGTH - len(date_prefix) - 1
                trimmed_base = base_stem[:max_slug].rstrip("-.")
                if not trimmed_base:
                    trimmed_base = fallback_stem[:max_slug].rstrip("-.")
                stem = _clamp_filename_stem(
                    f"{date_prefix}-{trimmed_base}",
                    f"{date_prefix}-{short_id}",
                )
            else:
                stem = _clamp_filename_stem(base_stem, fallback_stem)

        candidate = f"{stem}.md"
        if candidate.lower() in used_lower:
            counter = 2
            while True:
                suffix = f"-{counter}"
                max_base = _MAX_FILENAME_STEM_LENGTH - len(suffix)
                trimmed = stem[:max_base].rstrip("-.") or fallback_stem[:max_base].rstrip("-.")
                dedup_stem = _clamp_filename_stem(
                    f"{trimmed}{suffix}",
                    f"{fallback_stem[:max_base].rstrip('-.')}{suffix}",
                )
                candidate = f"{dedup_stem}.md"
                if candidate.lower() not in used_lower:
                    break
                counter += 1

        used_lower.add(candidate.lower())
        filenames.append(candidate)

    return filenames


def _zip_datetime_from_iso(exported_at: str) -> tuple[int, int, int, int, int, int]:
    """Converte timestamp ISO para tupla ZIP determinística (>= 1980-01-01)."""
    try:
        dt = datetime.fromisoformat(exported_at.replace("Z", "+00:00"))
        if dt.year >= 1980:
            return (dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second)
    except ValueError:
        pass
    return (1980, 1, 1, 0, 0, 0)


def _sanitize_download_filename(candidate: str, *, fmt: str, fallback: str) -> str:
    """Re-sanitiza nome de arquivo para uso seguro em Content-Disposition."""
    if not isinstance(candidate, str) or not candidate.strip():
        return fallback
    raw = candidate.strip()
    expected_suffix = f".{fmt}"
    if raw.lower().endswith(expected_suffix.lower()):
        raw_stem = raw[: -len(expected_suffix)]
    else:
        raw_stem = raw
    fallback_stem = (
        fallback[: -len(expected_suffix)] if fallback.endswith(expected_suffix) else fallback
    )
    safe_stem = _clamp_filename_stem(raw_stem, fallback_stem)
    if not safe_stem:
        return fallback
    return f"{safe_stem}.{fmt}"


def _render_yaml_frontmatter(
    bundle: list[dict[str, Any]],
    *,
    exported_at: str,
) -> str:
    """Renderiza bloco YAML frontmatter válido com escaping estrito e sanitização AC-12."""
    if len(bundle) == 1:
        src = bundle[0]["source"]
        title_val = _sanitize_markdown_text(str(src["title"]), collapse_newlines=True)
        source_id_line = f"source_id: {_yaml_quote(str(src['id']))}"
        source_kind_val = _sanitize_markdown_text(str(src["kind"]), collapse_newlines=True)
        source_url_val = _sanitize_frontmatter_url(src.get("canonical_url"))
        language_val = _sanitize_markdown_text(str(src["language"]), collapse_newlines=True)
    else:
        title_val = "Exportação Destilador"
        source_id_line = "source_id:\n" + "\n".join(
            f"  - {_yaml_quote(str(entry['source']['id']))}" for entry in bundle
        )
        kinds = {
            _sanitize_markdown_text(str(entry["source"]["kind"]), collapse_newlines=True)
            for entry in bundle
        }
        source_kind_val = next(iter(kinds)) if len(kinds) == 1 else "multi"
        source_url_val = ""
        langs = {
            _sanitize_markdown_text(str(entry["source"]["language"]), collapse_newlines=True)
            for entry in bundle
        }
        language_val = next(iter(langs)) if len(langs) == 1 else "mixed"

    subtitle_origin = _resolve_overall_subtitle_origin(bundle)
    subtitle_origin_line = (
        f"subtitle_origin: {_yaml_quote(subtitle_origin)}"
        if subtitle_origin
        else "subtitle_origin: null"
    )

    tags: list[str] = ["destilador"]
    for entry in bundle:
        kind_tag = _sanitize_tag(str(entry["source"]["kind"]))
        if kind_tag and kind_tag not in tags:
            tags.append(kind_tag)
        for ins in entry["insights"]:
            lens_tag = _sanitize_tag(str(ins.get("lens_key", "")))
            if lens_tag and lens_tag not in tags:
                tags.append(lens_tag)

    lines = [
        "---",
        f"title: {_yaml_quote(title_val)}",
        source_id_line,
        f"source_kind: {_yaml_quote(source_kind_val)}",
        f"source_url: {_yaml_quote(source_url_val)}",
        f"language: {_yaml_quote(language_val)}",
        f"exported_at: {_yaml_quote(exported_at)}",
        subtitle_origin_line,
        "tags:",
        *(f"  - {_yaml_quote(tag)}" for tag in tags),
        "---",
    ]
    return "\n".join(lines)


def _format_callout_lines(text: str) -> list[str]:
    """Prefixa cada linha de um texto sanitizado com `> ` para callouts Obsidian."""
    return [f"> {line}" if line else ">" for line in text.splitlines() or [""]]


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


def _resolve_export_sources(
    db: Database,
    *,
    source_id: str | None,
    scope_source_ids: list[str] | None,
    collection_id: str | None = None,
    tag_ids: list[str] | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Resolve apenas metadados leves das fontes ordenados por `created_at ASC, id ASC`."""
    scope_metadata: dict[str, Any] = {}
    has_collection = bool(collection_id and collection_id.strip())
    has_tags = bool(tag_ids and any(isinstance(t, str) and t.strip() for t in tag_ids))
    has_group_filter = has_collection or has_tags

    # Um filtro informado em branco nunca pode ampliar o escopo para a biblioteca inteira.
    if (collection_id is not None and not has_collection) or (tag_ids is not None and not has_tags):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Escopo de exportação vazio.",
            status_code=422,
        )

    with db.connect() as conn:
        if source_id is not None and not has_group_filter and scope_source_ids is None:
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
        elif has_group_filter or scope_source_ids is not None:
            effective_scope_ids = scope_source_ids
            if source_id is not None:
                merged = [source_id, *(scope_source_ids or [])]
                effective_scope_ids = merged

            if not has_group_filter and effective_scope_ids is not None:
                deduped = list(
                    dict.fromkeys(s.strip() for s in effective_scope_ids if s and s.strip())
                )
                if not deduped:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Escopo de exportação vazio.",
                        status_code=422,
                    )
                resolved_ids, scope_metadata = resolve_group_scope(
                    conn,
                    scope_source_ids=deduped,
                )
                if resolved_ids is None or len(resolved_ids) != len(deduped):
                    raise DestiladorError(
                        ErrorCode.NOT_FOUND,
                        "Uma ou mais fontes não foram encontradas ou foram excluídas.",
                        status_code=404,
                    )
            else:
                resolved_ids, scope_metadata = resolve_group_scope(
                    conn,
                    scope_source_ids=effective_scope_ids,
                    collection_id=collection_id,
                    tag_ids=tag_ids,
                )
                if not resolved_ids:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Nenhuma fonte ativa encontrada para os filtros selecionados.",
                        status_code=422,
                    )

            src_rows = []
            for sid_chunk in chunked(resolved_ids):
                placeholders = ",".join("?" for _ in sid_chunk)
                chunk_rows = conn.execute(
                    f"""
                    SELECT id, kind, canonical_url, external_id, title,
                           duration_ms, language, permission_basis, created_at
                    FROM sources
                    WHERE id IN ({placeholders}) AND deleted_at IS NULL
                    """,
                    sid_chunk,
                ).fetchall()
                src_rows.extend(chunk_rows)
            src_rows.sort(key=lambda r: (str(r["created_at"]), str(r["id"])))
            if not src_rows:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "Nenhuma fonte ativa encontrada para os filtros selecionados.",
                    status_code=422,
                )
        else:
            src_rows = conn.execute(
                """
                SELECT id, kind, canonical_url, external_id, title,
                       duration_ms, language, permission_basis, created_at
                FROM sources
                WHERE deleted_at IS NULL
                ORDER BY created_at ASC, id ASC
                """
            ).fetchall()
            if not src_rows:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Nenhuma fonte ativa encontrada para exportação.",
                    status_code=404,
                )

    source_metas: list[dict[str, Any]] = [
        {
            "id": str(src["id"]),
            "kind": str(src["kind"]),
            "canonical_url": src["canonical_url"],
            "external_id": src["external_id"],
            "title": str(src["title"]),
            "duration_ms": src["duration_ms"],
            "language": str(src["language"]),
            "permission_basis": str(src["permission_basis"]),
            "created_at": str(src["created_at"]),
        }
        for src in src_rows
    ]
    return source_metas, scope_metadata


def _load_source_entries_batch(
    conn: sqlite3.Connection,
    source_metas: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
    require_transcript: bool = False,
) -> list[dict[str, Any]]:
    """Carrega transcrições, segmentos, insights, destaques e notas para um lote de fontes."""
    source_ids = [str(src["id"]) for src in source_metas]
    if not source_ids:
        return []

    # 1) Batch latest transcript per source
    transcript_by_source: dict[str, Any] = {}
    for sid_chunk in chunked(source_ids):
        placeholders = ",".join("?" for _ in sid_chunk)
        t_rows = conn.execute(
            f"""
            SELECT id, source_id, method, model_name, model_version, language,
                   content_hash, duration_ms, created_at
            FROM (
                SELECT
                    id, source_id, method, model_name, model_version, language,
                    content_hash, duration_ms, created_at,
                    ROW_NUMBER() OVER (
                        PARTITION BY source_id
                        ORDER BY created_at DESC
                    ) AS rn
                FROM transcripts
                WHERE source_id IN ({placeholders})
            )
            WHERE rn = 1
            """,
            sid_chunk,
        ).fetchall()
        for t_row in t_rows:
            transcript_by_source[str(t_row["source_id"])] = t_row

    # 2) Batch segments for selected transcripts
    segments_by_transcript: dict[str, list[dict[str, Any]]] = {}
    if include_transcript or require_transcript:
        transcript_ids = [str(t_row["id"]) for t_row in transcript_by_source.values()]
        method_by_transcript = {
            str(t_row["id"]): str(t_row["method"]) for t_row in transcript_by_source.values()
        }
        for tid_chunk in chunked(transcript_ids):
            placeholders = ",".join("?" for _ in tid_chunk)
            seg_rows = conn.execute(
                f"""
                SELECT transcript_id, id, ordinal, start_ms, end_ms,
                       text, speaker, word_times_json
                FROM segments
                WHERE transcript_id IN ({placeholders})
                ORDER BY ordinal ASC, start_ms ASC
                """,
                tid_chunk,
            ).fetchall()
            for seg in seg_rows:
                tid = str(seg["transcript_id"])
                start_ms = int(seg["start_ms"])
                end_ms = int(seg["end_ms"])
                segments_by_transcript.setdefault(tid, []).append(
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
                                method_by_transcript[tid],
                                has_word_times(seg["word_times_json"]),
                            )
                        ),
                    }
                )

    # 3) Batch insights and insight evidence
    insights_by_source: dict[str, list[dict[str, Any]]] = {}
    if include_insights:
        raw_ins_by_source: dict[str, list[Any]] = {}
        all_insight_ids: list[str] = []
        for sid_chunk in chunked(source_ids):
            placeholders = ",".join("?" for _ in sid_chunk)
            ins_rows = conn.execute(
                f"""
                SELECT
                    r.source_id,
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
                WHERE r.source_id IN ({placeholders}) AND i.status = 'valid'
                ORDER BY i.relevance DESC, i.created_at ASC
                """,
                sid_chunk,
            ).fetchall()
            for ins in ins_rows:
                ins_sid = str(ins["source_id"])
                raw_ins_by_source.setdefault(ins_sid, []).append(ins)
                all_insight_ids.append(str(ins["id"]))

        evidences_by_insight: dict[str, list[dict[str, Any]]] = {}
        for ins_chunk in chunked(all_insight_ids):
            placeholders = ",".join("?" for _ in ins_chunk)
            ev_rows = conn.execute(
                f"""
                SELECT
                    e.insight_id,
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
                WHERE e.insight_id IN ({placeholders})
                ORDER BY e.position ASC, s.start_ms ASC
                """,
                ins_chunk,
            ).fetchall()
            for ev in ev_rows:
                start_ms = int(ev["start_ms"])
                end_ms = int(ev["end_ms"])
                evidences_by_insight.setdefault(str(ev["insight_id"]), []).append(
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
                                has_word_times(ev["word_times_json"]),
                            )
                        ),
                    }
                )

        for ins_sid, ins_list in raw_ins_by_source.items():
            insights_by_source[ins_sid] = [
                {
                    "id": str(ins["id"]),
                    "title": str(ins["title"]),
                    "claim": str(ins["claim"]),
                    "kind": str(ins["kind"]),
                    "support_kind": str(ins["support_kind"]),
                    "relevance": int(ins["relevance"]),
                    "lens_key": str(ins["lens_key"]),
                    "lens_title": str(ins["lens_title"]),
                    "references": evidences_by_insight.get(str(ins["id"]), []),
                }
                for ins in ins_list
            ]

    # 4) Batch highlights
    highlights_by_source: dict[str, list[dict[str, Any]]] = {}
    if include_highlights:
        for sid_chunk in chunked(source_ids):
            placeholders = ",".join("?" for _ in sid_chunk)
            hl_rows = conn.execute(
                f"""
                SELECT
                    id,
                    source_id,
                    transcript_id,
                    segment_id,
                    start_ms,
                    end_ms,
                    quote,
                    note,
                    created_at
                FROM transcript_highlights
                WHERE source_id IN ({placeholders})
                ORDER BY start_ms ASC, created_at ASC
                """,
                sid_chunk,
            ).fetchall()
            for hl in hl_rows:
                hl_start = int(hl["start_ms"])
                hl_end = int(hl["end_ms"])
                raw_hl_note = hl["note"]
                hl_note = (
                    str(raw_hl_note).strip()
                    if raw_hl_note is not None and str(raw_hl_note).strip()
                    else None
                )
                hl_sid = str(hl["source_id"])
                highlights_by_source.setdefault(hl_sid, []).append(
                    {
                        "id": str(hl["id"]),
                        "source_id": hl_sid,
                        "transcript_id": str(hl["transcript_id"]),
                        "segment_id": str(hl["segment_id"]),
                        "start_ms": hl_start,
                        "end_ms": hl_end,
                        "formatted_range": format_ms_range(hl_start, hl_end),
                        "quote": str(hl["quote"]).strip(),
                        "note": hl_note,
                        "created_at": str(hl["created_at"]),
                    }
                )

    # 5) Batch user notes
    notes_by_source: dict[str, list[dict[str, Any]]] = {}
    if include_notes:
        for sid_chunk in chunked(source_ids):
            placeholders = ",".join("?" for _ in sid_chunk)
            note_rows = conn.execute(
                f"""
                SELECT id, source_id, insight_id, note, created_at
                FROM user_notes
                WHERE source_id IN ({placeholders})
                ORDER BY created_at ASC
                """,
                sid_chunk,
            ).fetchall()
            for n_row in note_rows:
                n_sid = str(n_row["source_id"])
                notes_by_source.setdefault(n_sid, []).append(
                    {
                        "id": str(n_row["id"]),
                        "source_id": n_sid,
                        "insight_id": (
                            str(n_row["insight_id"]) if n_row["insight_id"] is not None else None
                        ),
                        "note": str(n_row["note"]).strip(),
                        "created_at": str(n_row["created_at"]),
                    }
                )

    bundle: list[dict[str, Any]] = []
    for src in source_metas:
        sid = str(src["id"])
        t_row = transcript_by_source.get(sid)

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
                segments = segments_by_transcript.get(str(t_row["id"]), [])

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
                "insights": insights_by_source.get(sid, []),
                "highlights": highlights_by_source.get(sid, []),
                "notes": notes_by_source.get(sid, []),
            }
        )

    return bundle


def _load_export_bundle(
    db: Database,
    *,
    source_id: str | None,
    scope_source_ids: list[str] | None,
    collection_id: str | None = None,
    tag_ids: list[str] | None = None,
    include_transcript: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
    require_transcript: bool,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    source_metas, scope_metadata = _resolve_export_sources(
        db,
        source_id=source_id,
        scope_source_ids=scope_source_ids,
        collection_id=collection_id,
        tag_ids=tag_ids,
    )
    with db.connect() as conn:
        bundle = _load_source_entries_batch(
            conn,
            source_metas,
            include_transcript=include_transcript,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
            require_transcript=require_transcript,
        )
    return bundle, scope_metadata


def _render_markdown_default(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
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
                            f"- [{ref['formatted_range']}] "
                            f"`source_id={ref['source_id']}` "
                            f"`segment_id={ref['segment_id']}` "
                            f'(`{ref["start_ms"]}-{ref["end_ms"]}ms`): "{quote}"'
                        )
                    else:
                        lines.append(
                            f"- `source_id={ref['source_id']}` "
                            f'`segment_id={ref["segment_id"]}`: "{quote}"'
                        )
                lines.append("")

        if include_highlights and entry.get("highlights"):
            lines.append("### Destaques")
            lines.append("")
            for hl in entry["highlights"]:
                quote = _sanitize_markdown_text(hl["quote"], collapse_newlines=True)
                if include_timestamps:
                    lines.append(
                        f"- [{hl['formatted_range']}] "
                        f"`source_id={hl['source_id']}` "
                        f"`segment_id={hl['segment_id']}` "
                        f'(`{hl["start_ms"]}-{hl["end_ms"]}ms`): "{quote}"'
                    )
                else:
                    lines.append(
                        f"- `source_id={hl['source_id']}` "
                        f'`segment_id={hl["segment_id"]}`: "{quote}"'
                    )
                if hl.get("note"):
                    safe_note = _sanitize_markdown_text(hl["note"], collapse_newlines=True)
                    lines.append(f"  - Nota: {safe_note}")
            lines.append("")

        if include_notes and entry.get("notes"):
            lines.append("### Notas pessoais")
            lines.append("")
            for note_item in entry["notes"]:
                safe_note = _sanitize_markdown_text(note_item["note"], collapse_newlines=True)
                if note_item.get("insight_id"):
                    lines.append(f"- (`insight_id={note_item['insight_id']}`): {safe_note}")
                else:
                    lines.append(f"- {safe_note}")
            lines.append("")

        if include_transcript:
            lines.append("### Transcrição")
            lines.append("")
            for seg in entry["segments"]:
                seg_text = _sanitize_markdown_text(seg["text"])
                if include_timestamps:
                    lines.append(f"- [{seg['formatted_range']}] `{seg['segment_id']}`: {seg_text}")
                else:
                    lines.append(f"- `{seg['segment_id']}`: {seg_text}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _render_markdown_obsidian(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
) -> str:
    lines: list[str] = []
    multi = len(bundle) > 1
    if multi:
        lines.extend(["# Exportação Destilador", ""])

    for entry in bundle:
        src = entry["source"]
        title = _sanitize_markdown_text(src["title"], collapse_newlines=True)
        safe_kind = _sanitize_markdown_text(src["kind"], collapse_newlines=True)
        safe_lang = _sanitize_markdown_text(src["language"], collapse_newlines=True)
        heading_prefix = "##" if multi else "#"
        section_prefix = "###" if multi else "##"
        item_prefix = "####" if multi else "###"

        lines.append(f"{heading_prefix} {title}")
        lines.append("")
        lines.append("> [!info] Source Metadata")
        lines.append(f"> - **source_id**: `{src['id']}`")
        lines.append(f"> - **source_kind**: `{safe_kind}`")
        lines.append(f"> - **language**: `{safe_lang}`")
        if src["canonical_url"]:
            lines.append(f"> - **source_url**: {_render_canonical_url_md(src['canonical_url'])}")
        if entry["subtitle_origin"]:
            lines.append(f"> - **subtitle_origin**: `{entry['subtitle_origin']}`")
        lines.append("")

        if include_insights:
            lines.append(f"{section_prefix} Insights")
            lines.append("")
            if not entry["insights"]:
                lines.append("Nenhum insight válido registrado para esta fonte.")
                lines.append("")
            for ins in entry["insights"]:
                ins_title = _sanitize_markdown_text(ins["title"], collapse_newlines=True)
                ins_claim = _sanitize_markdown_text(ins["claim"], collapse_newlines=True)
                lines.append(f"{item_prefix} {ins_title}")
                lines.append("")
                lines.append(f"> [!note] {ins_title}")
                lines.extend(_format_callout_lines(ins_claim))
                lines.append("")
                for ref in ins["references"]:
                    quote = _sanitize_markdown_text(ref["quote"])
                    if include_timestamps:
                        header = (
                            f"> [!quote] [{ref['formatted_range']}] "
                            f"`source_id={ref['source_id']}` "
                            f"`segment_id={ref['segment_id']}` "
                            f"(`{ref['start_ms']}-{ref['end_ms']}ms`)"
                        )
                    else:
                        header = (
                            f"> [!quote] `source_id={ref['source_id']}` "
                            f"`segment_id={ref['segment_id']}`"
                        )
                    lines.append(header)
                    lines.extend(_format_callout_lines(f'"{quote}"'))
                    lines.append("")

        if include_highlights and entry.get("highlights"):
            lines.append(f"{section_prefix} Highlights")
            lines.append("")
            for hl in entry["highlights"]:
                quote = _sanitize_markdown_text(hl["quote"])
                if include_timestamps:
                    header = (
                        f"> [!quote] [{hl['formatted_range']}] "
                        f"`source_id={hl['source_id']}` "
                        f"`segment_id={hl['segment_id']}` "
                        f"(`{hl['start_ms']}-{hl['end_ms']}ms`)"
                    )
                else:
                    header = (
                        f"> [!quote] `source_id={hl['source_id']}` `segment_id={hl['segment_id']}`"
                    )
                lines.append(header)
                lines.extend(_format_callout_lines(f'"{quote}"'))
                if hl.get("note"):
                    safe_note = _sanitize_markdown_text(hl["note"])
                    lines.append(">")
                    lines.extend(_format_callout_lines(f"**Nota:** {safe_note}"))
                lines.append("")

        if include_notes and entry.get("notes"):
            lines.append(f"{section_prefix} Notes")
            lines.append("")
            for note_item in entry["notes"]:
                safe_note = _sanitize_markdown_text(note_item["note"])
                if note_item.get("insight_id"):
                    lines.append(f"> [!note] `insight_id={note_item['insight_id']}`")
                else:
                    lines.append("> [!note] Personal Note")
                lines.extend(_format_callout_lines(safe_note))
                lines.append("")

        if include_transcript:
            lines.append(f"{section_prefix} Transcript")
            lines.append("")
            for seg in entry["segments"]:
                seg_text = _sanitize_markdown_text(seg["text"], collapse_newlines=True)
                if include_timestamps:
                    lines.append(f"- [{seg['formatted_range']}] `{seg['segment_id']}`: {seg_text}")
                else:
                    lines.append(f"- `{seg['segment_id']}`: {seg_text}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _render_markdown_logseq(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
) -> str:
    lines: list[str] = []
    for entry in bundle:
        src = entry["source"]
        title = _sanitize_markdown_text(src["title"], collapse_newlines=True)
        safe_kind = _sanitize_markdown_text(src["kind"], collapse_newlines=True)
        safe_lang = _sanitize_markdown_text(src["language"], collapse_newlines=True)

        lines.append(f"- # {title}")
        lines.append(f"  source-id:: `{src['id']}`")
        lines.append(f"  source-kind:: `{safe_kind}`")
        lines.append(f"  language:: `{safe_lang}`")
        if src["canonical_url"]:
            lines.append(f"  source-url:: {_render_canonical_url_md(src['canonical_url'])}")
        if entry["subtitle_origin"]:
            lines.append(f"  subtitle-origin:: `{entry['subtitle_origin']}`")

        if include_insights:
            lines.append("  - ## Insights")
            if not entry["insights"]:
                lines.append("    - Nenhum insight válido registrado para esta fonte.")
            for ins in entry["insights"]:
                ins_title = _sanitize_markdown_text(ins["title"], collapse_newlines=True)
                ins_claim = _sanitize_markdown_text(ins["claim"], collapse_newlines=True)
                lines.append(f"    - **{ins_title}**")
                lines.append(f"      - {ins_claim}")
                for ref in ins["references"]:
                    quote = _sanitize_markdown_text(ref["quote"], collapse_newlines=True)
                    if include_timestamps:
                        lines.append(
                            f"      - [{ref['formatted_range']}] "
                            f"`source_id={ref['source_id']}` "
                            f"`segment_id={ref['segment_id']}` "
                            f'(`{ref["start_ms"]}-{ref["end_ms"]}ms`): "{quote}"'
                        )
                    else:
                        lines.append(
                            f"      - `source_id={ref['source_id']}` "
                            f'`segment_id={ref["segment_id"]}`: "{quote}"'
                        )

        if include_highlights and entry.get("highlights"):
            lines.append("  - ## Highlights")
            for hl in entry["highlights"]:
                quote = _sanitize_markdown_text(hl["quote"], collapse_newlines=True)
                if include_timestamps:
                    lines.append(
                        f"    - [{hl['formatted_range']}] "
                        f"`source_id={hl['source_id']}` "
                        f"`segment_id={hl['segment_id']}` "
                        f'(`{hl["start_ms"]}-{hl["end_ms"]}ms`): "{quote}"'
                    )
                else:
                    lines.append(
                        f"    - `source_id={hl['source_id']}` "
                        f'`segment_id={hl["segment_id"]}`: "{quote}"'
                    )
                if hl.get("note"):
                    safe_note = _sanitize_markdown_text(hl["note"], collapse_newlines=True)
                    lines.append(f"      - Nota: {safe_note}")

        if include_notes and entry.get("notes"):
            lines.append("  - ## Notes")
            for note_item in entry["notes"]:
                safe_note = _sanitize_markdown_text(note_item["note"], collapse_newlines=True)
                if note_item.get("insight_id"):
                    lines.append(f"    - (`insight_id={note_item['insight_id']}`): {safe_note}")
                else:
                    lines.append(f"    - {safe_note}")

        if include_transcript:
            lines.append("  - ## Transcript")
            for seg in entry["segments"]:
                seg_text = _sanitize_markdown_text(seg["text"], collapse_newlines=True)
                if include_timestamps:
                    lines.append(
                        f"    - [{seg['formatted_range']}] `{seg['segment_id']}`: {seg_text}"
                    )
                else:
                    lines.append(f"    - `{seg['segment_id']}`: {seg_text}")

    return "\n".join(lines).rstrip() + "\n"


def _render_markdown_minimal(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
) -> str:
    lines: list[str] = []
    for entry in bundle:
        src = entry["source"]
        title = _sanitize_markdown_text(src["title"], collapse_newlines=True)
        lines.append(f"# {title}")
        lines.append("")
        if src["canonical_url"]:
            lines.append(_render_canonical_url_md(src["canonical_url"]))
            lines.append("")

        if include_insights:
            if not entry["insights"]:
                lines.append("Nenhum insight válido registrado para esta fonte.")
                lines.append("")
            for ins in entry["insights"]:
                ins_title = _sanitize_markdown_text(ins["title"], collapse_newlines=True)
                ins_claim = _sanitize_markdown_text(ins["claim"], collapse_newlines=True)
                lines.append(f"## {ins_title}")
                lines.append("")
                lines.append(ins_claim)
                lines.append("")
                for ref in ins["references"]:
                    quote = _sanitize_markdown_text(ref["quote"])
                    if include_timestamps:
                        lines.append(f'- [{ref["formatted_range"]}] "{quote}"')
                    else:
                        lines.append(f'- "{quote}"')
                lines.append("")

        if include_highlights and entry.get("highlights"):
            lines.append("## Highlights")
            lines.append("")
            for hl in entry["highlights"]:
                quote = _sanitize_markdown_text(hl["quote"], collapse_newlines=True)
                if include_timestamps:
                    lines.append(f'- [{hl["formatted_range"]}] "{quote}"')
                else:
                    lines.append(f'- "{quote}"')
                if hl.get("note"):
                    safe_note = _sanitize_markdown_text(hl["note"], collapse_newlines=True)
                    lines.append(f"  - Nota: {safe_note}")
            lines.append("")

        if include_notes and entry.get("notes"):
            lines.append("## Notes")
            lines.append("")
            for note_item in entry["notes"]:
                safe_note = _sanitize_markdown_text(note_item["note"], collapse_newlines=True)
                lines.append(f"- {safe_note}")
            lines.append("")

        if include_transcript:
            lines.append("## Transcript")
            lines.append("")
            for seg in entry["segments"]:
                seg_text = _sanitize_markdown_text(seg["text"])
                if include_timestamps:
                    lines.append(f"- [{seg['formatted_range']}] {seg_text}")
                else:
                    lines.append(f"- {seg_text}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _render_markdown(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
    markdown_preset: str = "default",
    include_frontmatter: bool = False,
    exported_at: str = "",
) -> str:
    if markdown_preset == "obsidian":
        body = _render_markdown_obsidian(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
        )
    elif markdown_preset == "logseq":
        body = _render_markdown_logseq(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
        )
    elif markdown_preset == "minimal":
        body = _render_markdown_minimal(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
        )
    else:
        body = _render_markdown_default(
            bundle,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
        )

    if include_frontmatter:
        frontmatter = _render_yaml_frontmatter(
            bundle,
            exported_at=exported_at or utc_now_iso(),
        )
        return f"{frontmatter}\n\n{body}"
    return body


def _render_txt(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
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

        if include_highlights and entry.get("highlights"):
            lines.append("DESTAQUES")
            lines.append("-" * 20)
            for hl in entry["highlights"]:
                if include_timestamps:
                    lines.append(
                        f"[{hl['formatted_range']}] "
                        f"source_id={hl['source_id']} segment_id={hl['segment_id']} "
                        f"({hl['start_ms']}-{hl['end_ms']}ms): {hl['quote']}"
                    )
                else:
                    lines.append(
                        f"source_id={hl['source_id']} segment_id={hl['segment_id']}: {hl['quote']}"
                    )
                if hl.get("note"):
                    lines.append(f"  Nota: {hl['note']}")
            lines.append("")

        if include_notes and entry.get("notes"):
            lines.append("NOTAS PESSOAIS")
            lines.append("-" * 20)
            for note_item in entry["notes"]:
                if note_item.get("insight_id"):
                    lines.append(f"* (insight_id={note_item['insight_id']}) {note_item['note']}")
                else:
                    lines.append(f"* {note_item['note']}")
            lines.append("")

        if include_transcript:
            lines.append("TRANSCRICAO")
            lines.append("-" * 20)
            for seg in entry["segments"]:
                if include_timestamps:
                    lines.append(f"[{seg['formatted_range']}] {seg['segment_id']}: {seg['text']}")
                else:
                    lines.append(f"{seg['segment_id']}: {seg['text']}")
            lines.append("")

    return "\n".join(lines).rstrip() + "\n"


def _strip_timestamps(item: dict[str, Any]) -> dict[str, Any]:
    return {k: v for k, v in item.items() if k not in ("start_ms", "end_ms", "formatted_range")}


def _render_json(
    bundle: list[dict[str, Any]],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
    exported_at: str,
) -> str:
    sources_out: list[dict[str, Any]] = []
    for entry in bundle:
        item: dict[str, Any] = {
            "source": entry["source"],
            "subtitle_origin": entry["subtitle_origin"],
            "include_transcript": include_transcript,
            "include_timestamps": include_timestamps,
            "include_highlights": include_highlights,
            "include_notes": include_notes,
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
        if include_highlights:
            highlights_raw = entry.get("highlights") or []
            item["highlights"] = (
                highlights_raw
                if include_timestamps
                else [_strip_timestamps(hl) for hl in highlights_raw]
            )
        if include_notes:
            item["notes"] = entry.get("notes") or []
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
        "include_highlights": include_highlights,
        "include_notes": include_notes,
        "sources": sources_out,
    }
    return json.dumps(payload, ensure_ascii=False, indent=2) + "\n"


def _render_srt(bundle: list[dict[str, Any]]) -> str:
    if len(bundle) > 1:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "O formato SRT suporta apenas a exportação de uma única fonte por vez.",
            status_code=422,
        )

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


def _hash_file_chunks(path: Path) -> tuple[str, int]:
    """Calcula `(sha256, bytes)` lendo o arquivo em blocos fixos sem carregar tudo em RAM."""
    hasher = hashlib.sha256()
    total_bytes = 0
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(_HASH_CHUNK_SIZE)
            if not chunk:
                break
            hasher.update(chunk)
            total_bytes += len(chunk)
    return hasher.hexdigest(), total_bytes


def _resolve_subtitle_origins_set(origins: set[str]) -> str | None:
    if not origins:
        return None
    if len(origins) == 1:
        return next(iter(origins))
    return "mixed"


def _stream_zip_export_to_file(
    db: Database,
    target_path: Path,
    source_metas: list[dict[str, Any]],
    entry_filenames: list[str],
    *,
    include_transcript: bool,
    include_timestamps: bool,
    include_insights: bool,
    include_highlights: bool = True,
    include_notes: bool = True,
    markdown_preset: str = "default",
    include_frontmatter: bool = False,
    exported_at: str = "",
    batch_size: int | None = None,
) -> tuple[str, int, str | None]:
    """Escreve um ZIP determinístico em disco por lotes de fontes sem acumular em RAM."""
    effective_batch = max(1, int(batch_size or EXPORT_ZIP_BATCH_SIZE))
    zip_dt = _zip_datetime_from_iso(exported_at)
    target_path.parent.mkdir(parents=True, exist_ok=True)
    subtitle_origins: set[str] = set()

    fd, tmp_name = tempfile.mkstemp(dir=str(target_path.parent), suffix=".tmp")
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fh:
            with zipfile.ZipFile(fh, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
                for start_idx in range(0, len(source_metas), effective_batch):
                    batch_metas = source_metas[start_idx : start_idx + effective_batch]
                    batch_filenames = entry_filenames[start_idx : start_idx + effective_batch]
                    with db.connect() as conn:
                        batch_entries = _load_source_entries_batch(
                            conn,
                            batch_metas,
                            include_transcript=include_transcript,
                            include_insights=include_insights,
                            include_highlights=include_highlights,
                            include_notes=include_notes,
                            require_transcript=False,
                        )
                    for entry, filename in zip(batch_entries, batch_filenames, strict=True):
                        if entry["subtitle_origin"]:
                            subtitle_origins.add(str(entry["subtitle_origin"]))
                        md_content = _render_markdown(
                            [entry],
                            include_transcript=include_transcript,
                            include_timestamps=include_timestamps,
                            include_insights=include_insights,
                            include_highlights=include_highlights,
                            include_notes=include_notes,
                            markdown_preset=markdown_preset,
                            include_frontmatter=include_frontmatter,
                            exported_at=exported_at,
                        )
                        info = zipfile.ZipInfo(filename=filename, date_time=zip_dt)
                        info.compress_type = zipfile.ZIP_DEFLATED
                        info.external_attr = 0o644 << 16
                        zf.writestr(info, md_content.encode("utf-8"))
                    del batch_entries
            fh.flush()
            os.fsync(fh.fileno())

        content_hash, byte_count = _hash_file_chunks(tmp_path)
        os.replace(tmp_name, target_path)
    except Exception:
        if os.path.exists(tmp_name):
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
        raise

    return content_hash, byte_count, _resolve_subtitle_origins_set(subtitle_origins)


def _atomic_write_bytes(target_path: Path, content_bytes: bytes) -> tuple[str, int]:
    """Grava arquivo binário atomicamente e retorna `(sha256, bytes)`."""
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


def _atomic_write_utf8(target_path: Path, content: str) -> tuple[str, int]:
    """Grava arquivo UTF-8 atomicamente e retorna `(sha256, bytes)`."""
    return _atomic_write_bytes(target_path, content.encode("utf-8"))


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
    collection_id: str | None = None,
    tag_ids: list[str] | None = None,
    fmt: str = "md",
    include_transcript: bool = False,
    include_timestamps: bool = True,
    include_insights: bool = True,
    include_highlights: bool = True,
    include_notes: bool = True,
    markdown_preset: str = "default",
    include_frontmatter: bool | None = None,
    filename_pattern: str = "export_id",
) -> dict[str, Any]:
    """Gera exportação segura (`md`/`txt`/`json`/`srt`/`zip`) e persiste metadados (AC-12)."""
    normalized_fmt = fmt.strip().lower() if isinstance(fmt, str) else ""
    if normalized_fmt not in SUPPORTED_EXPORT_FORMATS:
        supported = ", ".join(SUPPORTED_EXPORT_FORMATS)
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Formato de exportação inválido '{fmt}'. Use um de: {supported}.",
            status_code=422,
        )

    normalized_preset = markdown_preset.strip().lower() if isinstance(markdown_preset, str) else ""
    if normalized_preset not in SUPPORTED_MARKDOWN_PRESETS:
        supported_presets = ", ".join(SUPPORTED_MARKDOWN_PRESETS)
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Preset Markdown inválido '{markdown_preset}'. Use um de: {supported_presets}.",
            status_code=422,
        )

    normalized_pattern = (
        filename_pattern.strip().lower() if isinstance(filename_pattern, str) else ""
    )
    if normalized_pattern not in SUPPORTED_FILENAME_PATTERNS:
        supported_patterns = ", ".join(SUPPORTED_FILENAME_PATTERNS)
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Padrão de nome de arquivo inválido '{filename_pattern}'. "
            f"Use um de: {supported_patterns}.",
            status_code=422,
        )

    resolved_include_frontmatter = (
        bool(include_frontmatter)
        if include_frontmatter is not None
        else normalized_preset in ("obsidian", "logseq")
    )

    exported_at = utc_now_iso()
    export_id = new_uuid()
    safe_rel_name = f"{export_id}.{normalized_fmt}"
    resolved_exports_dir = Path(exports_dir).resolve()
    target_path = resolved_exports_dir / safe_rel_name
    meta_path: Path | None = None

    archive_entries: list[str] = []
    if normalized_fmt == "zip":
        source_metas, scope_metadata = _resolve_export_sources(
            db,
            source_id=source_id,
            scope_source_ids=scope_source_ids,
            collection_id=collection_id,
            tag_ids=tag_ids,
        )
        lightweight_entries = [{"source": meta} for meta in source_metas]
        archive_entries = _build_zip_entry_filenames(
            lightweight_entries,
            filename_pattern=normalized_pattern,
            exported_at=exported_at,
        )
        suggested_filename = _build_suggested_filename(
            lightweight_entries,
            export_id=export_id,
            fmt=normalized_fmt,
            filename_pattern=normalized_pattern,
            exported_at=exported_at,
            scope_metadata=scope_metadata,
        )
        content_hash, byte_count, subtitle_origin = _stream_zip_export_to_file(
            db,
            target_path,
            source_metas,
            archive_entries,
            include_transcript=include_transcript,
            include_timestamps=include_timestamps,
            include_insights=include_insights,
            include_highlights=include_highlights,
            include_notes=include_notes,
            markdown_preset=normalized_preset,
            include_frontmatter=resolved_include_frontmatter,
            exported_at=exported_at,
        )
        db_source_id = (
            source_id
            if source_id is not None
            else (source_metas[0]["id"] if len(source_metas) == 1 else None)
        )
        bundle_source_ids = list(
            dict.fromkeys(str(meta["id"]) for meta in source_metas if meta.get("id"))
        )
    else:
        require_transcript = normalized_fmt == "srt"
        bundle, scope_metadata = _load_export_bundle(
            db,
            source_id=source_id,
            scope_source_ids=scope_source_ids,
            collection_id=collection_id,
            tag_ids=tag_ids,
            include_transcript=include_transcript,
            include_insights=include_insights,
            include_highlights=include_highlights and not require_transcript,
            include_notes=include_notes and not require_transcript,
            require_transcript=require_transcript,
        )
        if normalized_fmt == "md":
            content_bytes = _render_markdown(
                bundle,
                include_transcript=include_transcript,
                include_timestamps=include_timestamps,
                include_insights=include_insights,
                include_highlights=include_highlights,
                include_notes=include_notes,
                markdown_preset=normalized_preset,
                include_frontmatter=resolved_include_frontmatter,
                exported_at=exported_at,
            ).encode("utf-8")
        elif normalized_fmt == "txt":
            content_bytes = _render_txt(
                bundle,
                include_transcript=include_transcript,
                include_timestamps=include_timestamps,
                include_insights=include_insights,
                include_highlights=include_highlights,
                include_notes=include_notes,
            ).encode("utf-8")
        elif normalized_fmt == "json":
            content_bytes = _render_json(
                bundle,
                include_transcript=include_transcript,
                include_timestamps=include_timestamps,
                include_insights=include_insights,
                include_highlights=include_highlights,
                include_notes=include_notes,
                exported_at=exported_at,
            ).encode("utf-8")
        else:
            content_bytes = _render_srt(bundle).encode("utf-8")

        suggested_filename = _build_suggested_filename(
            bundle,
            export_id=export_id,
            fmt=normalized_fmt,
            filename_pattern=normalized_pattern,
            exported_at=exported_at,
            scope_metadata=scope_metadata,
        )
        content_hash, byte_count = _atomic_write_bytes(target_path, content_bytes)
        subtitle_origin = _resolve_overall_subtitle_origin(bundle)
        db_source_id = (
            source_id
            if source_id is not None
            else (bundle[0]["source"]["id"] if len(bundle) == 1 else None)
        )
        bundle_source_ids = list(
            dict.fromkeys(
                str(entry["source"]["id"])
                for entry in bundle
                if isinstance(entry.get("source"), dict) and entry["source"].get("id")
            )
        )

    if db_source_id is not None and db_source_id not in bundle_source_ids:
        bundle_source_ids.insert(0, db_source_id)

    try:
        if suggested_filename != f"destilador-{export_id}.{normalized_fmt}":
            meta_path = resolved_exports_dir / f"{safe_rel_name}.meta.json"
            _atomic_write_utf8(
                meta_path,
                json.dumps({"suggested_filename": suggested_filename}, ensure_ascii=False),
            )

        with db.connect() as conn:
            conn.execute(
                """
                INSERT INTO exports (id, source_id, format, content_hash, safe_path, exported_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (export_id, db_source_id, normalized_fmt, content_hash, safe_rel_name, exported_at),
            )
            for sid in bundle_source_ids:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO export_sources (export_id, source_id)
                    VALUES (?, ?)
                    """,
                    (export_id, sid),
                )
    except Exception:
        for artifact in (meta_path, target_path):
            if artifact is not None and artifact.exists():
                try:
                    artifact.unlink()
                except OSError:
                    pass
        raise

    return {
        "export_id": export_id,
        "source_id": db_source_id,
        "source_count": len(bundle_source_ids),
        "archive_entries": archive_entries,
        "format": normalized_fmt,
        "content_hash": content_hash,
        "bytes": byte_count,
        "include_transcript": include_transcript,
        "include_highlights": include_highlights,
        "include_notes": include_notes,
        "subtitle_origin": subtitle_origin,
        "exported_at": exported_at,
        "suggested_filename": suggested_filename,
        "markdown_preset": normalized_preset,
        "include_frontmatter": resolved_include_frontmatter,
        "filename_pattern": normalized_pattern,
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
            "SELECT id, source_id, format, safe_path FROM exports WHERE id = ?",
            (export_id,),
        ).fetchone()
        if row is None:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Exportação não encontrada.",
                status_code=404,
            )

        linked_source_ids: list[str] = []
        if row["source_id"] is not None:
            linked_source_ids.append(str(row["source_id"]))
        es_rows = conn.execute(
            "SELECT source_id FROM export_sources WHERE export_id = ?",
            (export_id,),
        ).fetchall()
        for es_row in es_rows:
            sid = str(es_row["source_id"])
            if sid not in linked_source_ids:
                linked_source_ids.append(sid)

        if linked_source_ids:
            active_count = 0
            for sid_chunk in chunked(linked_source_ids):
                placeholders = ",".join("?" for _ in sid_chunk)
                active_count_row = conn.execute(
                    f"""
                    SELECT COUNT(*) AS cnt
                    FROM sources
                    WHERE id IN ({placeholders}) AND deleted_at IS NULL
                    """,
                    sid_chunk,
                ).fetchone()
                active_count += int(active_count_row["cnt"]) if active_count_row is not None else 0
            if active_count != len(linked_source_ids):
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Exportação indisponível porque uma ou mais fontes foram excluídas.",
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

    fallback_filename = f"destilador-{export_id}.{fmt}"
    safe_filename = fallback_filename
    meta_path = (root_dir / f"{safe_path}.meta.json").resolve()
    if meta_path.parent == root_dir and meta_path.is_file():
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            if isinstance(meta, dict) and isinstance(meta.get("suggested_filename"), str):
                safe_filename = _sanitize_download_filename(
                    meta["suggested_filename"],
                    fmt=fmt,
                    fallback=fallback_filename,
                )
        except (OSError, json.JSONDecodeError):
            safe_filename = fallback_filename

    media_type = _MEDIA_TYPES.get(fmt, "application/octet-stream")
    return resolved_file, safe_filename, media_type
