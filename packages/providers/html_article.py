"""Extrator local de legibilidade HTML para artigos web (100% offline/local, anti-SSRF)."""

from __future__ import annotations

import html
import re
from dataclasses import dataclass
from html.parser import HTMLParser

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.subtitles import SubtitleSegment
from packages.providers.url_rss import FetcherFn, ResolverFn, safe_fetch_with_redirects

MAX_ARTICLE_HTML_BYTES = 5 * 1024 * 1024
ALLOWED_HTML_MIME_TYPES: frozenset[str] = frozenset({"text/html", "application/xhtml+xml"})
_IGNORED_TAGS: frozenset[str] = frozenset(
    {
        "script",
        "style",
        "noscript",
        "nav",
        "header",
        "footer",
        "aside",
        "iframe",
        "svg",
        "canvas",
        "form",
        "button",
        "template",
    }
)
_BLOCK_TAGS: frozenset[str] = frozenset(
    {
        "p",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "li",
        "blockquote",
        "pre",
        "article",
        "section",
        "div",
        "br",
        "tr",
    }
)
_WHITESPACE_RE = re.compile(r"\s+")
_CHARSET_RE = re.compile(r"charset\s*=\s*['\"]?([a-zA-Z0-9._-]+)", re.IGNORECASE)


@dataclass(frozen=True, slots=True)
class ExtractedArticle:
    """Resultado limpo da extração local de um artigo HTML."""

    final_url: str
    title: str | None
    paragraphs: list[str]
    cleaned_text: str
    segments: list[SubtitleSegment]


class _ReadabilityHtmlParser(HTMLParser):
    """Parser HTML baseado em stdlib que remove chrome/scripts e coleta blocos legíveis."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._ignored_depth = 0
        self._in_title = False
        self._in_main_or_article = 0
        self._title_parts: list[str] = []
        self._main_paragraphs: list[str] = []
        self._all_paragraphs: list[str] = []
        self._current_buf: list[str] = []

    def _flush_buffer(self) -> None:
        if not self._current_buf:
            return
        raw = "".join(self._current_buf)
        self._current_buf.clear()
        cleaned = _WHITESPACE_RE.sub(" ", html.unescape(raw)).strip()
        if len(cleaned) < 2:
            return
        self._all_paragraphs.append(cleaned)
        if self._in_main_or_article > 0:
            self._main_paragraphs.append(cleaned)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        _ = attrs
        t = tag.lower()
        if t in _IGNORED_TAGS:
            self._flush_buffer()
            self._ignored_depth += 1
            return
        if self._ignored_depth > 0:
            return
        if t == "title":
            self._in_title = True
            return
        if t in ("article", "main"):
            self._flush_buffer()
            self._in_main_or_article += 1
            return
        if t in _BLOCK_TAGS:
            self._flush_buffer()

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in _IGNORED_TAGS:
            if self._ignored_depth > 0:
                self._ignored_depth -= 1
            return
        if self._ignored_depth > 0:
            return
        if t == "title":
            self._in_title = False
            return
        if t in ("article", "main"):
            self._flush_buffer()
            if self._in_main_or_article > 0:
                self._in_main_or_article -= 1
            return
        if t in _BLOCK_TAGS:
            self._flush_buffer()

    def handle_data(self, data: str) -> None:
        if self._ignored_depth > 0:
            return
        if self._in_title:
            self._title_parts.append(data)
            return
        self._current_buf.append(data)

    def finalize(self) -> tuple[str | None, list[str]]:
        self._flush_buffer()
        raw_title = _WHITESPACE_RE.sub(" ", "".join(self._title_parts)).strip()
        title = raw_title or None
        chosen = self._main_paragraphs if self._main_paragraphs else self._all_paragraphs
        # Deduplicate adjacent identical fragments
        deduped: list[str] = []
        for para in chosen:
            if not deduped or deduped[-1] != para:
                deduped.append(para)
        return title, deduped


def _decode_html_bytes(body: bytes, content_type: str | None) -> str:
    encoding = "utf-8"
    if content_type:
        match = _CHARSET_RE.search(content_type)
        if match:
            encoding = match.group(1).strip()
    try:
        return body.decode(encoding, errors="replace")
    except LookupError:
        return body.decode("utf-8", errors="replace")


def _paragraphs_to_segments(paragraphs: list[str]) -> list[SubtitleSegment]:
    """Converte parágrafos em segmentos com offsets monotônicos válidos (`end_ms > start_ms`)."""
    segments: list[SubtitleSegment] = []
    cursor_ms = 0
    for idx, paragraph in enumerate(paragraphs):
        word_count = max(1, len(paragraph.split()))
        # ~3 words/sec reading pace, bounded to [1000ms, 60000ms]
        duration_ms = max(1000, min(60_000, int((word_count / 3.0) * 1000)))
        start_ms = cursor_ms
        end_ms = start_ms + duration_ms
        segments.append(
            SubtitleSegment(
                ordinal=idx,
                start_ms=start_ms,
                end_ms=end_ms,
                text=paragraph,
            )
        )
        cursor_ms = end_ms
    return segments


def extract_readable_article_from_html(html_text: str, final_url: str) -> ExtractedArticle:
    """Extrai título e parágrafos limpos de um documento HTML."""
    parser = _ReadabilityHtmlParser()
    parser.feed(html_text)
    parser.close()
    title, paragraphs = parser.finalize()
    if not paragraphs:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Não foi possível extrair texto legível do artigo HTML.",
            status_code=422,
        )
    segments = _paragraphs_to_segments(paragraphs)
    cleaned_text = "\n\n".join(paragraphs)
    return ExtractedArticle(
        final_url=final_url,
        title=title,
        paragraphs=paragraphs,
        cleaned_text=cleaned_text,
        segments=segments,
    )


def fetch_and_extract_article(
    url: str,
    *,
    fetcher: FetcherFn | None = None,
    resolver: ResolverFn | None = None,
    max_bytes: int = MAX_ARTICLE_HTML_BYTES,
    timeout_s: float = 15.0,
) -> ExtractedArticle:
    """Baixa uma página HTML via `safe_fetch_with_redirects` e extrai texto legível localmente."""
    final_url, body, headers = safe_fetch_with_redirects(
        url,
        fetcher=fetcher,
        resolver=resolver,
        max_bytes=max_bytes,
        timeout_s=timeout_s,
    )
    raw_ct = str(headers.get("content-type") or "").strip()
    mime = raw_ct.split(";", 1)[0].strip().lower()
    if mime not in ALLOWED_HTML_MIME_TYPES:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            (
                "Tipo de conteúdo não suportado para artigo web "
                f"({mime or 'desconhecido'}). Esperado text/html ou application/xhtml+xml."
            ),
            status_code=422,
        )
    html_text = _decode_html_bytes(body, raw_ct)
    return extract_readable_article_from_html(html_text, final_url)


def article_to_snapshot_bytes(article: ExtractedArticle) -> bytes:
    """Serializa o texto limpo do artigo como UTF-8 para armazenamento em BlobStore."""
    parts: list[str] = []
    if article.title:
        parts.append(f"# {article.title}")
    parts.append(article.cleaned_text)
    return ("\n\n".join(parts) + "\n").encode("utf-8")


__all__: list[str] = [
    "ALLOWED_HTML_MIME_TYPES",
    "MAX_ARTICLE_HTML_BYTES",
    "ExtractedArticle",
    "article_to_snapshot_bytes",
    "extract_readable_article_from_html",
    "fetch_and_extract_article",
]
