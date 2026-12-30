"""Testes unitários e de integração para validação, extração e upload síncrono de documentos."""

from __future__ import annotations

import io
import zipfile
from pathlib import Path

import pytest
from fastapi import FastAPI, Header, Request
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient
from pypdf import PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.documents import extract_document_segments
from packages.providers.media_validator import (
    DOCUMENT_EXTENSIONS,
    MAX_ZIP_ENTRIES,
    preflight_check,
    validate_filename_and_extension,
    validate_magic_bytes,
)
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.jobs import JobRepository
from services.api.routes_ingest import create_ingest_router
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

TEST_TOKEN = "test-bearer-token-documents"


def _make_pdf_bytes(paragraphs: list[str] | None = None) -> bytes:
    """Cria um PDF válido em memória (com texto opcional ou página em branco sem texto)."""
    writer = PdfWriter()
    page = writer.add_blank_page(width=612, height=792)
    if paragraphs:
        font = DictionaryObject(
            {
                NameObject("/Type"): NameObject("/Font"),
                NameObject("/Subtype"): NameObject("/Type1"),
                NameObject("/BaseFont"): NameObject("/Helvetica"),
            }
        )
        font_ref = writer._add_object(font)
        page[NameObject("/Resources")] = DictionaryObject(
            {NameObject("/Font"): DictionaryObject({NameObject("/F1"): font_ref})}
        )
        ops = ["BT", "/F1 12 Tf", "72 720 Td"]
        for idx, para in enumerate(paragraphs):
            escaped = para.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
            if idx > 0:
                ops.append("0 -24 Td")
            ops.append(f"({escaped}) Tj")
        ops.append("ET")
        stream = DecodedStreamObject()
        stream.set_data("\n".join(ops).encode("latin-1"))
        stream_ref = writer._add_object(stream)
        page[NameObject("/Contents")] = stream_ref
    buf = io.BytesIO()
    writer.write(buf)
    return buf.getvalue()


def _make_docx_bytes(paragraphs: list[str]) -> bytes:
    """Cria um arquivo DOCX mínimo válido em memória."""
    body_xml = "".join(f"<w:p><w:r><w:t>{p}</w:t></w:r></w:p>" for p in paragraphs)
    doc_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        f"<w:body>{body_xml}</w:body>"
        "</w:document>"
    )
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("word/document.xml", doc_xml.encode("utf-8"))
    return buf.getvalue()


def _make_epub_bytes(chapters: list[tuple[str, str]]) -> bytes:
    """Cria um arquivo EPUB mínimo válido em memória com container.xml, OPF e capítulos XHTML."""
    container_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        "<rootfiles>"
        '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
        "</rootfiles>"
        "</container>"
    )
    manifest_items = "".join(
        f'<item id="ch{i}" href="{href}" media-type="application/xhtml+xml"/>'
        for i, (href, _) in enumerate(chapters, start=1)
    )
    spine_items = "".join(f'<itemref idref="ch{i}"/>' for i in range(1, len(chapters) + 1))
    opf_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
        f"<manifest>{manifest_items}</manifest>"
        f"<spine>{spine_items}</spine>"
        "</package>"
    )
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("mimetype", b"application/epub+zip")
        zf.writestr("META-INF/container.xml", container_xml.encode("utf-8"))
        zf.writestr("OEBPS/content.opf", opf_xml.encode("utf-8"))
        for href, xhtml in chapters:
            zf.writestr(f"OEBPS/{href}", xhtml.encode("utf-8"))
    return buf.getvalue()


def _make_plain_zip_bytes(entries: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, content in entries.items():
            zf.writestr(name, content)
    return buf.getvalue()


def _build_test_app(tmp_path: Path) -> tuple[TestClient, Database, BlobStore]:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()
    blobs = BlobStore(tmp_path / "blobs")

    def auth_dep(authorization: str | None = Header(default=None)) -> dict[str, str]:
        if authorization != f"Bearer {TEST_TOKEN}":
            raise DestiladorError(
                ErrorCode.UNAUTHORIZED,
                "Autenticação obrigatória.",
                status_code=401,
            )
        return {"id": "sess-doc-test"}

    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def handle_domain_error(_request: Request, exc: DestiladorError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={
                "error": {
                    "code": exc.code,
                    "message": exc.message,
                    "retryable": exc.retryable,
                }
            },
        )

    app.include_router(create_ingest_router(db=db, blobs=blobs, auth_dep=auth_dep))
    return TestClient(app), db, blobs


def _auth_headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {TEST_TOKEN}"}


def test_document_extensions_magic_bytes_and_security_rejections() -> None:
    assert DOCUMENT_EXTENSIONS == frozenset({".pdf", ".epub", ".docx", ".md", ".txt"})

    for fname, expected_ext in (
        ("paper.pdf", ".pdf"),
        ("livro.epub", ".epub"),
        ("relatorio.docx", ".docx"),
        ("notas.md", ".md"),
        ("resumo.txt", ".txt"),
    ):
        _, ext = validate_filename_and_extension(fname)
        assert ext == expected_ext

    pdf_bytes = _make_pdf_bytes(["Arquitetura local-first com SQLite WAL."])
    docx_bytes = _make_docx_bytes(["Primeiro parágrafo técnico.", "Segundo parágrafo prático."])
    epub_bytes = _make_epub_bytes(
        [
            (
                "ch1.xhtml",
                "<html><head><style>body{color:red}</style></head>"
                "<body><h1>Capítulo 1</h1><p>Conteúdo técnico do livro.</p>"
                "<script>alert(1)</script></body></html>",
            )
        ]
    )

    assert validate_magic_bytes(pdf_bytes, ".pdf") == "application/pdf"
    assert (
        validate_magic_bytes(docx_bytes, ".docx")
        == "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    )
    assert validate_magic_bytes(epub_bytes, ".epub") == "application/epub+zip"
    assert validate_magic_bytes(b"# Titulo\n\nTexto em Markdown.\n", ".md") == "text/markdown"
    assert validate_magic_bytes(b"Texto simples UTF-8.\n", ".txt") == "text/plain"

    # Assinatura PDF rejeitada em extensões que não sejam .pdf.
    for other_ext in (".txt", ".md", ".mp3", ".srt", ".docx"):
        with pytest.raises(DestiladorError) as exc_info:
            validate_magic_bytes(pdf_bytes, other_ext)
        assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
        assert exc_info.value.status_code == 422

    # Assinatura ZIP rejeitada em extensões que não sejam .docx/.epub.
    for other_ext in (".txt", ".md", ".mp3", ".pdf"):
        with pytest.raises(DestiladorError) as exc_info:
            validate_magic_bytes(docx_bytes, other_ext)
        assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
        assert exc_info.value.status_code == 422

    # ZIP comum renomeado para .docx ou .epub sem estrutura interna esperada é rejeitado.
    plain_zip = _make_plain_zip_bytes({"hello.txt": b"not an office doc"})
    for zip_ext in (".docx", ".epub"):
        with pytest.raises(DestiladorError) as exc_info:
            validate_magic_bytes(plain_zip, zip_ext)
        assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
        assert exc_info.value.status_code == 422

    # Executáveis, GZIP e HTML/script disfarçados continuam rejeitados para todas as extensões.
    for payload in (
        b"MZ\x90\x00\x03\x00",
        b"\x7fELF\x02\x01\x01\x00",
        b"\x1f\x8b\x08\x00\x00\x00",
        b"<!doctype html><html><body>x</body></html>",
        b"<script>alert(1)</script>",
        b"<?php echo 1; ?>",
        b"#!/bin/sh\necho hi\n",
    ):
        for ext in (".pdf", ".docx", ".epub", ".md", ".txt"):
            with pytest.raises(DestiladorError) as exc_info:
                validate_magic_bytes(payload, ext)
            assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
            assert exc_info.value.status_code == 422


def test_zip_bomb_limits_and_path_traversal_rejected() -> None:
    # Excede MAX_ZIP_ENTRIES.
    many_entries = {f"f_{i}.txt": b"x" for i in range(MAX_ZIP_ENTRIES + 2)}
    many_entries["word/document.xml"] = b"<w:document/>"
    too_many_zip = _make_plain_zip_bytes(many_entries)
    with pytest.raises(DestiladorError) as exc_entries:
        validate_magic_bytes(too_many_zip, ".docx")
    assert exc_entries.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_entries.value.status_code == 422

    # Entrada com path traversal interno.
    traversal_zip = _make_plain_zip_bytes(
        {
            "word/document.xml": b"<w:document/>",
            "../evil.txt": b"nope",
        }
    )
    with pytest.raises(DestiladorError) as exc_trav:
        validate_magic_bytes(traversal_zip, ".docx")
    assert exc_trav.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_trav.value.status_code == 422


def test_zip_backslash_traversal_and_xml_entities_rejected() -> None:
    traversal_zip = _make_plain_zip_bytes(
        {"word/document.xml": b"<w:document/>", "sub\\..\\..\\evil.txt": b"nope"}
    )
    with pytest.raises(DestiladorError):
        validate_magic_bytes(traversal_zip, ".docx")
    with pytest.raises(DestiladorError):
        extract_document_segments(traversal_zip, ".docx")

    xml = (
        '<?xml version="1.0" encoding="{}"?><!DOCTYPE d [<!ENTITY a "x">]><d><p><t>&a;</t></p></d>'
    )
    for encoding in ("utf-8", "utf-16"):
        payload = _make_plain_zip_bytes(
            {"word/document.xml": xml.format(encoding).encode(encoding)}
        )
        with pytest.raises(DestiladorError, match="ENTITY"):
            extract_document_segments(payload, ".docx")


def test_pdf_page_limit_rejected(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("packages.providers.documents.MAX_PDF_PAGES", 0)
    with pytest.raises(DestiladorError, match="páginas"):
        extract_document_segments(_make_pdf_bytes(["texto"]), ".pdf")


def test_document_upload_has_own_size_limit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr("services.api.routes_ingest.MAX_TEXT_UPLOAD_BYTES", 8)
    client, _, _ = _build_test_app(tmp_path)
    response = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("nota.txt", b"texto maior que oito bytes", "text/plain")},
        data={"title": "Nota", "permission_confirmed": "true"},
    )
    assert response.status_code == 413


def test_preflight_documents_supported_without_asr() -> None:
    for filename in ("artigo.pdf", "livro.epub", "relatorio.docx", "notas.md", "texto.txt"):
        res = preflight_check(
            kind="document",
            filename=filename,
            size_bytes=4096,
            language="pt-BR",
            permission_confirmed=True,
        )
        assert res["supported"] is True
        assert res["requires_asr"] is False
        assert any("ASR" in w for w in res["warnings"])


def test_document_extractors_produce_monotonic_segments_and_reject_scanned_pdf() -> None:
    pdf_bytes = _make_pdf_bytes(["Primeiro bloco do PDF", "Segundo bloco do PDF"])
    pdf_segs = extract_document_segments(pdf_bytes, ".pdf")
    assert len(pdf_segs) >= 1
    assert "Primeiro bloco do PDF" in " ".join(s.text for s in pdf_segs)
    for idx, seg in enumerate(pdf_segs):
        assert seg.ordinal == idx
        assert seg.start_ms >= 0
        assert seg.end_ms > seg.start_ms
        if idx > 0:
            assert seg.start_ms >= pdf_segs[idx - 1].end_ms

    # PDF sem camada de texto (escaneado / somente imagem) -> 422 com orientação sobre OCR.
    blank_pdf = _make_pdf_bytes(paragraphs=None)
    with pytest.raises(DestiladorError) as exc_scan:
        extract_document_segments(blank_pdf, ".pdf")
    assert exc_scan.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_scan.value.status_code == 422
    assert "OCR" in exc_scan.value.message

    docx_segs = extract_document_segments(
        _make_docx_bytes(["Introdução ao projeto.", "Conclusão prática."]),
        ".docx",
    )
    assert [s.text for s in docx_segs] == ["Introdução ao projeto.", "Conclusão prática."]

    epub_segs = extract_document_segments(
        _make_epub_bytes(
            [
                ("ch1.xhtml", "<html><body><h1>Título</h1><p>Parágrafo 1.</p></body></html>"),
                ("ch2.xhtml", "<html><body><p>Parágrafo 2.</p></body></html>"),
            ]
        ),
        ".epub",
    )
    assert [s.text for s in epub_segs] == ["Título", "Parágrafo 1.", "Parágrafo 2."]

    md_segs = extract_document_segments(
        b"\xef\xbb\xbf# Resumo\r\n\r\nPrimeiro bloco.\r\n\r\nSegundo bloco.\r\n",
        ".md",
    )
    assert [s.text for s in md_segs] == ["# Resumo", "Primeiro bloco.", "Segundo bloco."]


def test_single_and_batch_document_uploads_fts_dedup_and_rejections(tmp_path: Path) -> None:
    client, db, _blobs = _build_test_app(tmp_path)

    pdf_bytes = _make_pdf_bytes(["Pesquisa sobre destilacao local com SQLite FTS5."])
    docx_bytes = _make_docx_bytes(["Especificacao tecnica em DOCX.", "Lista de verificacao."])
    epub_bytes = _make_epub_bytes(
        [
            (
                "ch1.xhtml",
                "<html><body><h2>Capitulo Unico</h2><p>Texto EPUB pesquisavel.</p></body></html>",
            )
        ]
    )
    md_bytes = b"# Notas de Estudo\n\nConceito de busca hibrida local.\n"
    txt_bytes = b"Anotacao simples em texto puro.\n\nSegundo paragrafo de teste.\n"

    # Upload individual de cada formato de documento -> 201 sem ASR.
    samples = [
        ("paper.pdf", pdf_bytes, "application/pdf", "FTS5"),
        (
            "spec.docx",
            docx_bytes,
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "Especificacao",
        ),
        ("book.epub", epub_bytes, "application/epub+zip", "pesquisavel"),
        ("notes.md", md_bytes, "text/markdown", "hibrida"),
        ("plain.txt", txt_bytes, "text/plain", "Anotacao"),
    ]
    created_pdf_source_id = ""
    for fname, payload, content_type, search_token in samples:
        resp = client.post(
            "/v1/sources/upload",
            headers=_auth_headers(),
            files={"file": (fname, payload, content_type)},
            data={"title": f"Doc {fname}", "language": "pt-BR", "permission_confirmed": "true"},
        )
        assert resp.status_code == 201, resp.text
        body = resp.json()
        assert body["asr_required"] is False
        assert body["asr_skipped"] is True
        assert body["transcript_id"]
        assert body["segment_count"] >= 1
        if fname == "paper.pdf":
            created_pdf_source_id = body["source_id"]

        with db.connect() as conn:
            src_row = conn.execute(
                "SELECT kind, duration_ms FROM sources WHERE id = ?", (body["source_id"],)
            ).fetchone()
            assert src_row is not None
            assert src_row["kind"] == "document"
            assert src_row["duration_ms"] is None

            tr_row = conn.execute(
                "SELECT method FROM transcripts WHERE id = ?", (body["transcript_id"],)
            ).fetchone()
            assert tr_row is not None
            assert tr_row["method"] == "document_extract"

            fts_rows = conn.execute(
                "SELECT entity_type, source_id FROM search_fts WHERE search_fts MATCH ?",
                (search_token,),
            ).fetchall()
            assert any(
                r["entity_type"] == "segment" and r["source_id"] == body["source_id"]
                for r in fts_rows
            )

        tr_list_resp = client.get(
            f"/v1/sources/{body['source_id']}/transcripts",
            headers=_auth_headers(),
        )
        assert tr_list_resp.status_code == 200
        tr_list_body = tr_list_resp.json()
        assert tr_list_body["source_kind"] == "document"
        assert tr_list_body["is_timed"] is False
        assert len(tr_list_body["items"]) == 1
        assert tr_list_body["items"][0]["method"] == "document_extract"
        assert tr_list_body["items"][0]["source_kind"] == "document"
        assert tr_list_body["items"][0]["is_timed"] is False

    # Deduplicação SHA-256 -> 409 com existing_source_id.
    dup_pdf = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("copia_paper.pdf", pdf_bytes, "application/pdf")},
        data={"title": "Cópia PDF", "language": "pt-BR", "permission_confirmed": "true"},
    )
    assert dup_pdf.status_code == 409
    assert dup_pdf.json()["existing_source_id"] == created_pdf_source_id

    # Upload de PDF escaneado sem texto -> 422 VALIDATION_ERROR com mensagem acionável.
    scanned_resp = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("scan.pdf", _make_pdf_bytes(None), "application/pdf")},
        data={"title": "PDF Escaneado", "language": "pt-BR", "permission_confirmed": "true"},
    )
    assert scanned_resp.status_code == 422
    assert scanned_resp.json()["error"]["code"] == ErrorCode.VALIDATION_ERROR
    assert "OCR" in scanned_resp.json()["error"]["message"]

    # Arquivo vazio, PDF inválido, executável renomeado e ZIP simples -> 422.
    bad_uploads = [
        ("empty.txt", b"", "text/plain"),
        ("fake.pdf", b"not-a-pdf-header", "application/pdf"),
        ("evil.pdf", b"MZ\x90\x00\x03\x00", "application/pdf"),
        ("archive.zip", _make_plain_zip_bytes({"a.txt": b"x"}), "application/zip"),
        ("fake.docx", _make_plain_zip_bytes({"a.txt": b"x"}), "application/octet-stream"),
    ]
    for bad_name, bad_payload, bad_mime in bad_uploads:
        bad_resp = client.post(
            "/v1/sources/upload",
            headers=_auth_headers(),
            files={"file": (bad_name, bad_payload, bad_mime)},
            data={"title": f"Bad {bad_name}", "language": "pt-BR", "permission_confirmed": "true"},
        )
        assert bad_resp.status_code == 422
        assert bad_resp.json()["error"]["code"] == ErrorCode.VALIDATION_ERROR

    # Upload em lote misto: Markdown + EPUB + MP3.
    batch_resp = client.post(
        "/v1/sources/upload/batch",
        headers=_auth_headers(),
        files=[
            ("files", ("lote_notas.md", b"# Lote\n\nNota em lote.\n", "text/markdown")),
            (
                "files",
                (
                    "lote_livro.epub",
                    _make_epub_bytes(
                        [("c1.xhtml", "<html><body><p>Capitulo em lote.</p></body></html>")]
                    ),
                    "application/epub+zip",
                ),
            ),
            ("files", ("lote_audio.mp3", b"ID3\x04\x00\x00\x00\x00\x00\x00", "audio/mpeg")),
        ],
        data={"language": "pt-BR", "permission_confirmed": "true"},
    )
    assert batch_resp.status_code == 201, batch_resp.text
    batch_body = batch_resp.json()
    assert batch_body["created_count"] == 3
    assert batch_body["error_count"] == 0
    by_name = {item["filename"]: item for item in batch_body["items"]}
    assert by_name["lote_notas.md"]["asr_required"] is False
    assert by_name["lote_notas.md"]["asr_skipped"] is True
    assert by_name["lote_notas.md"]["transcript_id"]
    assert by_name["lote_livro.epub"]["asr_required"] is False
    assert by_name["lote_livro.epub"]["asr_skipped"] is True
    assert by_name["lote_livro.epub"]["transcript_id"]
    assert by_name["lote_audio.mp3"]["asr_required"] is True
    assert "transcript_id" not in by_name["lote_audio.mp3"]


def test_worker_pipeline_processes_document_and_skips_transcribing(tmp_path: Path) -> None:
    client, db, _blobs = _build_test_app(tmp_path)

    md_content = (
        b"# Arquitetura Local-First\n\n"
        b"O comando `pytest -q` valida rapidamente todas as rotas e invariantes do SQLite.\n\n"
        b"O modo WAL permite leituras concorrentes enquanto o worker indexa novos segmentos.\n"
    )
    upload = client.post(
        "/v1/sources/upload",
        headers=_auth_headers(),
        files={"file": ("arquitetura.md", md_content, "text/markdown")},
        data={
            "title": "Arquitetura Local-First",
            "language": "pt-BR",
            "permission_confirmed": "true",
        },
    )
    assert upload.status_code == 201
    source_id = upload.json()["source_id"]

    job_repo = JobRepository(db)
    job, created = job_repo.enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lens_keys": ["technical"], "model_profile": "mock", "reuse_transcript": True},
        idempotency_key="doc-worker-test-1",
    )
    assert created is True

    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path))
    processed = engine.run_once(worker_id="worker-doc-test")
    assert processed is not None
    assert processed["id"] == job["id"]
    assert processed["state"] == "succeeded"
    assert processed["checkpoint"]["asr_called"] is False
    assert processed["checkpoint"]["transcribing_skipped"] is True

    with db.connect() as conn:
        chunk_count = conn.execute(
            "SELECT COUNT(*) FROM chunks WHERE transcript_id = ?",
            (upload.json()["transcript_id"],),
        ).fetchone()[0]
        run_count = conn.execute(
            "SELECT COUNT(*) FROM runs WHERE source_id = ? AND status = 'succeeded'",
            (source_id,),
        ).fetchone()[0]
    assert chunk_count >= 1
    assert run_count >= 1


def test_relevance_map_groups_non_timed_by_ordinal_ranges_and_keeps_timed_windows() -> None:
    from services.api.routes_insights import _build_relevance_map

    items = [
        {
            "status": "valid",
            "relevance": 3,
            "evidence": [
                {"segment_ordinal": 0, "start_ms": 0, "end_ms": 1_000},
                {"segment_ordinal": 4, "start_ms": 4_000, "end_ms": 5_000},
            ],
        },
        {
            "status": "valid",
            "relevance": 2,
            "evidence": [
                {"segment_ordinal": 12, "start_ms": 65_000, "end_ms": 70_000},
            ],
        },
    ]

    non_timed_map = _build_relevance_map(items, is_timed=False)
    assert [b["formatted_range"] for b in non_timed_map] == ["Trechos 1–10", "Trechos 11–20"]
    assert non_timed_map[0]["window_start_ms"] == 0
    assert non_timed_map[0]["window_end_ms"] == 5_000
    assert non_timed_map[0]["insight_count"] == 1
    assert non_timed_map[1]["window_start_ms"] == 65_000
    assert non_timed_map[1]["window_end_ms"] == 70_000

    timed_map = _build_relevance_map(items, is_timed=True)
    assert [b["formatted_range"] for b in timed_map] == ["00:00–01:00", "01:00–02:00"]
