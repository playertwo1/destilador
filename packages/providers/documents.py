"""Extração leve e síncrona de segmentos de texto para documentos locais (PDF/EPUB/DOCX/MD/TXT)."""

from __future__ import annotations

import html
import io
import posixpath
import re
import xml.etree.ElementTree as ET
import zipfile
from html.parser import HTMLParser
from pathlib import PurePosixPath

from pypdf import PdfReader
from pypdf.errors import PdfReadError

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.media_validator import (
    MAX_ZIP_ENTRIES,
    MAX_ZIP_ENTRY_BYTES,
    MAX_ZIP_UNCOMPRESSED_BYTES,
)
from packages.providers.subtitles import SubtitleSegment

SEGMENT_DURATION_MS = 1000
MAX_SEGMENT_CHARS = 2000
MAX_PDF_PAGES = 5000

_MULTI_SPACE_RE = re.compile(r"[ \t\f\v]+")
_BLANK_LINES_RE = re.compile(r"\n{2,}")
_XML_ENTITY_RE = re.compile(rb"<!\s*entity\b", re.IGNORECASE)
_HTML_BLOCK_TAGS: frozenset[str] = frozenset(
    {
        "p",
        "div",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "li",
        "blockquote",
        "pre",
        "section",
        "article",
        "tr",
        "dt",
        "dd",
        "br",
    }
)
_HTML_SKIP_TAGS: frozenset[str] = frozenset({"script", "style", "head", "noscript"})


def _validation_error(message: str) -> DestiladorError:
    return DestiladorError(
        ErrorCode.VALIDATION_ERROR,
        message,
        status_code=422,
    )


def _normalize_whitespace(text: str) -> str:
    lines = [_MULTI_SPACE_RE.sub(" ", line).strip() for line in text.splitlines()]
    joined = " ".join(line for line in lines if line)
    return _MULTI_SPACE_RE.sub(" ", joined).strip()


def _split_long_block(text: str, max_chars: int = MAX_SEGMENT_CHARS) -> list[str]:
    if len(text) <= max_chars:
        return [text]

    parts: list[str] = []
    remaining = text
    while len(remaining) > max_chars:
        window = remaining[:max_chars]
        split_at = max(window.rfind(". "), window.rfind("! "), window.rfind("? "))
        if split_at >= max_chars // 2:
            split_at += 1
        else:
            split_at = window.rfind(" ")
        if split_at <= 0:
            split_at = max_chars
        chunk = remaining[:split_at].strip()
        if chunk:
            parts.append(chunk)
        remaining = remaining[split_at:].strip()
    if remaining:
        parts.append(remaining)
    return parts


def _build_segments(raw_blocks: list[str]) -> list[SubtitleSegment]:
    normalized_blocks: list[str] = []
    for raw in raw_blocks:
        cleaned = _normalize_whitespace(raw)
        if not cleaned:
            continue
        normalized_blocks.extend(_split_long_block(cleaned))

    return [
        SubtitleSegment(
            ordinal=idx,
            start_ms=idx * SEGMENT_DURATION_MS,
            end_ms=(idx + 1) * SEGMENT_DURATION_MS,
            text=block,
        )
        for idx, block in enumerate(normalized_blocks)
    ]


def _parse_xml(xml_bytes: bytes) -> ET.Element:
    """Faz o parse de XML interno recusando declarações ENTITY (expansão de entidades)."""
    # Remover NULs cobre também XML em UTF-16.
    if _XML_ENTITY_RE.search(xml_bytes.replace(b"\x00", b"")):
        raise _validation_error("XML interno do documento contém ENTITY não permitido.")
    return ET.fromstring(xml_bytes)


def _read_zip_member_limited(
    zf: zipfile.ZipFile,
    info: zipfile.ZipInfo,
    remaining_budget: int,
) -> bytes:
    """Lê uma entrada ZIP em streaming aplicando limites reais de descompressão."""
    limit = min(MAX_ZIP_ENTRY_BYTES, remaining_budget)
    if info.file_size > limit:
        raise _validation_error("Conteúdo descompactado do documento excede o limite de segurança.")
    chunks: list[bytes] = []
    read_total = 0
    with zf.open(info, "r") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            read_total += len(chunk)
            if read_total > limit:
                raise _validation_error(
                    "Conteúdo descompactado do documento excede o limite de segurança."
                )
            chunks.append(chunk)
    return b"".join(chunks)


def _open_safe_zip(data: bytes) -> tuple[zipfile.ZipFile, dict[str, zipfile.ZipInfo]]:
    """Abre um arquivo ZIP validando contagem de entradas, caminhos e tamanho descompactado."""
    try:
        zf = zipfile.ZipFile(io.BytesIO(data), "r")
    except (zipfile.BadZipFile, OSError, ValueError, RuntimeError) as exc:
        raise _validation_error("Arquivo compactado inválido ou corrompido.") from exc

    infos = zf.infolist()
    if len(infos) > MAX_ZIP_ENTRIES:
        zf.close()
        raise _validation_error(
            f"Arquivo compactado excede o limite de {MAX_ZIP_ENTRIES} entradas internas."
        )

    total_uncompressed = 0
    by_name: dict[str, zipfile.ZipInfo] = {}
    for info in infos:
        name = info.filename.replace("\\", "/")
        if name.startswith("/") or ".." in PurePosixPath(name).parts:
            zf.close()
            raise _validation_error("Contêiner ZIP contém caminho interno inválido.")
        if info.file_size > MAX_ZIP_ENTRY_BYTES:
            zf.close()
            raise _validation_error(
                "Entrada interna do documento excede o limite máximo descompactado."
            )
        total_uncompressed += info.file_size
        if total_uncompressed > MAX_ZIP_UNCOMPRESSED_BYTES:
            zf.close()
            raise _validation_error(
                "Tamanho descompactado do documento excede o limite de segurança."
            )
        by_name[name] = info
    return zf, by_name


class _HtmlBlockExtractor(HTMLParser):
    """Extrator leve de blocos de texto de documentos XHTML/HTML de EPUB."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.blocks: list[str] = []
        self._current: list[str] = []
        self._skip_depth = 0

    def _flush(self) -> None:
        if not self._current:
            return
        text = "".join(self._current).strip()
        self._current.clear()
        if text:
            self.blocks.append(text)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        lower = tag.lower()
        if lower in _HTML_SKIP_TAGS:
            self._skip_depth += 1
            return
        if self._skip_depth == 0 and lower in _HTML_BLOCK_TAGS:
            self._flush()

    def handle_endtag(self, tag: str) -> None:
        lower = tag.lower()
        if lower in _HTML_SKIP_TAGS:
            if self._skip_depth > 0:
                self._skip_depth -= 1
            return
        if self._skip_depth == 0 and lower in _HTML_BLOCK_TAGS:
            self._flush()

    def handle_data(self, data: str) -> None:
        if self._skip_depth == 0:
            self._current.append(data)

    def finish(self) -> list[str]:
        self._flush()
        return self.blocks


def _extract_html_blocks(raw_html: str) -> list[str]:
    parser = _HtmlBlockExtractor()
    parser.feed(raw_html)
    parser.close()
    return [html.unescape(block) for block in parser.finish()]


def extract_pdf_segments(data: bytes) -> list[SubtitleSegment]:
    """Extrai segmentos de texto de um PDF com camada de texto embutida via pypdf."""
    try:
        reader = PdfReader(io.BytesIO(data))
        if reader.is_encrypted:
            raise _validation_error("PDF protegido por senha não é suportado para extração.")
        if len(reader.pages) > MAX_PDF_PAGES:
            raise _validation_error(f"PDF excede o limite de {MAX_PDF_PAGES} páginas.")
        raw_blocks: list[str] = []
        for page in reader.pages:
            raw_page_text = page.extract_text() or ""
            page_text = raw_page_text.replace("\r\n", "\n").replace("\r", "\n").strip()
            if not page_text:
                continue
            raw_blocks.extend(_BLANK_LINES_RE.split(page_text))
    except DestiladorError:
        raise
    except (PdfReadError, OSError, ValueError, RuntimeError, KeyError, TypeError) as exc:
        raise _validation_error("PDF inválido ou corrompido para extração de texto.") from exc

    segments = _build_segments(raw_blocks)
    if not segments:
        raise _validation_error(
            "PDF sem camada de texto extraível. PDFs escaneados ou somente imagem "
            "requerem OCR antes da importação."
        )
    return segments


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.rsplit("}", 1)[1]
    return tag


def extract_docx_segments(data: bytes) -> list[SubtitleSegment]:
    """Extrai parágrafos de texto de um arquivo DOCX usando zipfile + ElementTree."""
    zf, by_name = _open_safe_zip(data)
    try:
        doc_info = by_name.get("word/document.xml")
        if doc_info is None:
            raise _validation_error("Arquivo DOCX inválido: 'word/document.xml' ausente.")
        xml_bytes = _read_zip_member_limited(zf, doc_info, MAX_ZIP_UNCOMPRESSED_BYTES)
    finally:
        zf.close()

    try:
        root = _parse_xml(xml_bytes)
    except ET.ParseError as exc:
        raise _validation_error("Conteúdo XML interno do DOCX está corrompido.") from exc

    raw_blocks: list[str] = []
    for elem in root.iter():
        if _local_tag(elem.tag) != "p":
            continue
        parts: list[str] = []
        for child in elem.iter():
            tag_name = _local_tag(child.tag)
            if tag_name == "t" and child.text:
                parts.append(child.text)
            elif tag_name == "tab":
                parts.append(" ")
            elif tag_name in {"br", "cr"}:
                parts.append("\n")
        paragraph = "".join(parts).strip()
        if paragraph:
            raw_blocks.append(paragraph)

    segments = _build_segments(raw_blocks)
    if not segments:
        raise _validation_error("Arquivo DOCX não contém texto extraível.")
    return segments


def _resolve_epub_content_paths(
    zf: zipfile.ZipFile,
    by_name: dict[str, zipfile.ZipInfo],
    remaining_budget: int,
) -> tuple[list[str], int]:
    container_info = by_name.get("META-INF/container.xml")
    if container_info is None:
        raise _validation_error("Arquivo EPUB inválido: 'META-INF/container.xml' ausente.")

    container_bytes = _read_zip_member_limited(zf, container_info, remaining_budget)
    remaining_budget -= len(container_bytes)

    try:
        container_root = _parse_xml(container_bytes)
    except ET.ParseError as exc:
        raise _validation_error("Arquivo 'META-INF/container.xml' do EPUB corrompido.") from exc

    opf_path: str | None = None
    for elem in container_root.iter():
        if _local_tag(elem.tag) == "rootfile":
            candidate = elem.attrib.get("full-path", "").strip()
            if candidate:
                opf_path = candidate
                break

    content_paths: list[str] = []
    if opf_path and opf_path in by_name:
        opf_info = by_name[opf_path]
        opf_bytes = _read_zip_member_limited(zf, opf_info, remaining_budget)
        remaining_budget -= len(opf_bytes)
        try:
            opf_root = _parse_xml(opf_bytes)
        except ET.ParseError as exc:
            raise _validation_error("Manifesto OPF do EPUB está corrompido.") from exc

        opf_dir = posixpath.dirname(opf_path)
        manifest_by_id: dict[str, tuple[str, str]] = {}
        for elem in opf_root.iter():
            if _local_tag(elem.tag) == "item":
                item_id = elem.attrib.get("id", "").strip()
                href = elem.attrib.get("href", "").strip()
                media_type = elem.attrib.get("media-type", "").strip().lower()
                if item_id and href:
                    manifest_by_id[item_id] = (href, media_type)

        for elem in opf_root.iter():
            if _local_tag(elem.tag) == "itemref":
                idref = elem.attrib.get("idref", "").strip()
                manifest_entry = manifest_by_id.get(idref)
                if manifest_entry is None:
                    continue
                href, media_type = manifest_entry
                if media_type and "html" not in media_type and "xml" not in media_type:
                    continue
                joined = posixpath.normpath(posixpath.join(opf_dir, href)) if opf_dir else href
                joined = joined.lstrip("/")
                if joined in by_name:
                    content_paths.append(joined)

    if not content_paths:
        content_paths = sorted(
            name for name in by_name if name.lower().endswith((".xhtml", ".html", ".htm"))
        )

    return content_paths, remaining_budget


def extract_epub_segments(data: bytes) -> list[SubtitleSegment]:
    """Extrai seções e parágrafos de texto de um arquivo EPUB usando zipfile + ElementTree."""
    zf, by_name = _open_safe_zip(data)
    raw_blocks: list[str] = []
    try:
        remaining_budget = MAX_ZIP_UNCOMPRESSED_BYTES
        content_paths, remaining_budget = _resolve_epub_content_paths(zf, by_name, remaining_budget)
        for path in content_paths:
            info = by_name[path]
            doc_bytes = _read_zip_member_limited(zf, info, remaining_budget)
            remaining_budget -= len(doc_bytes)
            decoded = doc_bytes.decode("utf-8", errors="replace")
            raw_blocks.extend(_extract_html_blocks(decoded))
    finally:
        zf.close()

    segments = _build_segments(raw_blocks)
    if not segments:
        raise _validation_error("Arquivo EPUB não contém texto extraível.")
    return segments


def extract_text_segments(data: bytes) -> list[SubtitleSegment]:
    """Extrai parágrafos normalizados de arquivos UTF-8 Markdown (.md) ou texto puro (.txt)."""
    try:
        decoded = data.decode("utf-8").lstrip("\ufeff")
    except UnicodeDecodeError as exc:
        raise _validation_error(
            "Documento de texto deve estar codificado em UTF-8 válido."
        ) from exc

    normalized = decoded.replace("\r\n", "\n").replace("\r", "\n").strip()
    if not normalized:
        raise _validation_error("Documento de texto está vazio.")

    raw_blocks = _BLANK_LINES_RE.split(normalized)
    segments = _build_segments(raw_blocks)
    if not segments:
        raise _validation_error("Documento de texto não contém conteúdo extraível.")
    return segments


def extract_document_segments(data: bytes, ext: str) -> list[SubtitleSegment]:
    """Despacha a extração síncrona de segmentos conforme a extensão do documento."""
    normalized_ext = ext.strip().lower()
    if not normalized_ext.startswith("."):
        normalized_ext = f".{normalized_ext}"

    if normalized_ext == ".pdf":
        return extract_pdf_segments(data)
    if normalized_ext == ".docx":
        return extract_docx_segments(data)
    if normalized_ext == ".epub":
        return extract_epub_segments(data)
    if normalized_ext in {".md", ".txt"}:
        return extract_text_segments(data)
    raise _validation_error(f"Formato de documento não suportado: '{ext}'.")
