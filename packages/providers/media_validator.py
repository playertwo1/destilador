"""Validação de mídia, magic bytes, limites de upload e preflight."""

from __future__ import annotations

import hashlib
import io
import os
import re
import tempfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any
from urllib.parse import urlsplit

import anyio

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.url_rss import ResolverFn, SupportedUrlAdapter

DEFAULT_MAX_UPLOAD_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB
DEFAULT_MAX_DURATION_MS = 10_800_000  # 3 horas

# Documentos e legendas são lidos inteiros em memória; mídia segue só o limite geral.
MAX_TEXT_UPLOAD_BYTES = 100 * 1024 * 1024  # 100 MiB

MAX_ZIP_ENTRIES = 1000
MAX_ZIP_UNCOMPRESSED_BYTES = 100 * 1024 * 1024  # 100 MiB
MAX_ZIP_ENTRY_BYTES = 20 * 1024 * 1024  # 20 MiB

MEDIA_EXTENSIONS: frozenset[str] = frozenset({".mp3", ".mp4", ".m4a", ".wav", ".ogg", ".webm"})
SUBTITLE_EXTENSIONS: frozenset[str] = frozenset({".srt", ".vtt"})
DOCUMENT_EXTENSIONS: frozenset[str] = frozenset({".pdf", ".epub", ".docx", ".md", ".txt"})
ALLOWED_EXTENSIONS: frozenset[str] = MEDIA_EXTENSIONS | SUBTITLE_EXTENSIONS | DOCUMENT_EXTENSIONS

_MIME_BY_EXT: dict[str, str] = {
    ".mp3": "audio/mpeg",
    ".mp4": "video/mp4",
    ".m4a": "audio/mp4",
    ".wav": "audio/wav",
    ".ogg": "audio/ogg",
    ".webm": "video/webm",
    ".srt": "application/x-subrip",
    ".vtt": "text/vtt",
    ".pdf": "application/pdf",
    ".epub": "application/epub+zip",
    ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ".md": "text/markdown",
    ".txt": "text/plain",
}

_DISGUISED_SCRIPT_RE = re.compile(
    rb"^\s*(?:<!doctype\s+html|<html|<script|<\?php|#!/)",
    re.IGNORECASE,
)
_BINARY_MAGIC_PREFIXES: tuple[bytes, ...] = (
    b"MZ",  # PE / Windows executable
    b"\x7fELF",  # ELF executable
    b"\x1f\x8b",  # GZIP
)
_ZIP_MAGIC = b"PK\x03\x04"
_PDF_MAGIC = b"%PDF-"
_ZIP_DOCUMENT_REQUIRED_ENTRY: dict[str, str] = {
    ".docx": "word/document.xml",
    ".epub": "META-INF/container.xml",
}


def validate_filename_and_extension(filename: str | None) -> tuple[str, str]:
    """Valida segurança do nome do arquivo e extensão permitida.

    Retorna `(safe_filename, normalized_ext)`.
    """
    if not filename or "\x00" in filename:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Nome de arquivo ausente ou inválido.",
            status_code=422,
        )
    if "/" in filename or "\\" in filename or ".." in filename or ":" in filename:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Nome de arquivo contém sequência de path traversal não permitida.",
            status_code=422,
        )
    clean_name = Path(filename).name.strip()
    if not clean_name or clean_name in {".", ".."}:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Nome de arquivo inválido.",
            status_code=422,
        )
    ext = Path(clean_name).suffix.lower()
    if ext not in ALLOWED_EXTENSIONS:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Extensão '{ext or '(sem extensão)'}' não é suportada.",
            status_code=422,
        )
    return clean_name, ext


def _is_mp3_magic(data: bytes) -> bool:
    if len(data) < 3:
        return False
    if data[:3] == b"ID3":
        return True
    return len(data) >= 2 and data[0] == 0xFF and (data[1] & 0xE0) == 0xE0


def _is_mp4_or_m4a_magic(data: bytes) -> bool:
    return len(data) >= 12 and data[4:8] == b"ftyp"


def _is_wav_magic(data: bytes) -> bool:
    return len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WAVE"


def _is_ogg_magic(data: bytes) -> bool:
    return len(data) >= 4 and data[:4] == b"OggS"


def _is_webm_magic(data: bytes) -> bool:
    return len(data) >= 4 and data[:4] == b"\x1a\x45\xdf\xa3"


def _validate_zip_document_structure(data: bytes, required_entry: str) -> bool:
    """Valida estrutura interna e limites de segurança de contêiner ZIP (DOCX/EPUB)."""
    try:
        with zipfile.ZipFile(io.BytesIO(data), "r") as zf:
            infos = zf.infolist()
            if len(infos) > MAX_ZIP_ENTRIES:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    f"Arquivo compactado excede o limite de {MAX_ZIP_ENTRIES} entradas internas.",
                    status_code=422,
                )
            total_uncompressed = 0
            names: set[str] = set()
            for info in infos:
                name = info.filename.replace("\\", "/")
                if name.startswith("/") or ".." in PurePosixPath(name).parts:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Contêiner ZIP contém caminho interno inválido.",
                        status_code=422,
                    )
                if info.file_size > MAX_ZIP_ENTRY_BYTES:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Entrada interna do documento excede o limite máximo descompactado.",
                        status_code=422,
                    )
                total_uncompressed += info.file_size
                if total_uncompressed > MAX_ZIP_UNCOMPRESSED_BYTES:
                    raise DestiladorError(
                        ErrorCode.VALIDATION_ERROR,
                        "Tamanho descompactado do documento excede o limite de segurança.",
                        status_code=422,
                    )
                names.add(name)
            return required_entry in names
    except DestiladorError:
        raise
    except (zipfile.BadZipFile, OSError, ValueError, RuntimeError):
        return False


def validate_magic_bytes(data: bytes, ext: str) -> str:
    """Valida magic bytes reais do arquivo contra a extensão declarada.

    Retorna o MIME type normalizado quando válido.
    """
    normalized_ext = ext.lower() if ext.startswith(".") else f".{ext.lower()}"
    if normalized_ext not in ALLOWED_EXTENSIONS:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Extensão '{normalized_ext}' não é permitida.",
            status_code=422,
        )
    if not data:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Arquivo vazio não é permitido.",
            status_code=422,
        )

    head = data[:512]
    if any(head.startswith(prefix) for prefix in _BINARY_MAGIC_PREFIXES):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Assinatura binária proibida ou incompatível com o formato permitido.",
            status_code=422,
        )
    if head.startswith(_PDF_MAGIC) and normalized_ext != ".pdf":
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Assinatura PDF permitida apenas para arquivos .pdf.",
            status_code=422,
        )
    if head.startswith(_ZIP_MAGIC) and normalized_ext not in _ZIP_DOCUMENT_REQUIRED_ENTRY:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Assinatura ZIP permitida apenas para documentos .docx e .epub válidos.",
            status_code=422,
        )
    if _DISGUISED_SCRIPT_RE.match(head):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Conteúdo HTML/script disfarçado rejeitado.",
            status_code=422,
        )

    if normalized_ext == ".mp3":
        valid = _is_mp3_magic(head)
    elif normalized_ext in {".mp4", ".m4a"}:
        valid = _is_mp4_or_m4a_magic(head)
    elif normalized_ext == ".wav":
        valid = _is_wav_magic(head)
    elif normalized_ext == ".ogg":
        valid = _is_ogg_magic(head)
    elif normalized_ext == ".webm":
        valid = _is_webm_magic(head)
    elif normalized_ext == ".pdf":
        valid = head.startswith(_PDF_MAGIC)
    elif normalized_ext in _ZIP_DOCUMENT_REQUIRED_ENTRY:
        required_entry = _ZIP_DOCUMENT_REQUIRED_ENTRY[normalized_ext]
        valid = head.startswith(_ZIP_MAGIC) and _validate_zip_document_structure(
            data, required_entry
        )
    elif normalized_ext in SUBTITLE_EXTENSIONS or normalized_ext in {".md", ".txt"}:
        if b"\x00" in data:
            valid = False
        else:
            try:
                decoded = data.decode("utf-8").lstrip("\ufeff")
            except UnicodeDecodeError:
                valid = False
            else:
                valid = bool(decoded.strip())
                if valid and normalized_ext == ".vtt":
                    first_line = decoded.splitlines()[0].strip()
                    valid = first_line.startswith("WEBVTT")
    else:
        valid = False

    if not valid:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Magic bytes não correspondem ao formato declarado ({normalized_ext}).",
            status_code=422,
        )
    return _MIME_BY_EXT[normalized_ext]


async def stream_upload_to_tempfile(
    upload_file: Any,
    max_bytes: int = DEFAULT_MAX_UPLOAD_BYTES,
    chunk_size: int = 1024 * 1024,
    head_bytes: int = 512,
    temp_dir: Path | None = None,
) -> tuple[Path, str, int, bytes]:
    """Faz streaming do upload para arquivo temporário calculando SHA-256 incremental.

    Operações bloqueantes de disco, hash e fsync são descarregadas via `anyio.to_thread.run_sync`
    para manter o event loop do FastAPI responsivo durante uploads grandes.

    Retorna `(temp_path, sha256_hex, total_bytes, head_sample)`.
    """
    hasher = hashlib.sha256()
    head = bytearray()
    total = 0
    tmp_path: Path | None = None

    def _open_temp() -> Any:
        if temp_dir is not None:
            Path(temp_dir).mkdir(parents=True, exist_ok=True)
        return tempfile.NamedTemporaryFile(dir=temp_dir, delete=False)

    def _write_and_hash(fh: Any, data: bytes) -> None:
        hasher.update(data)
        fh.write(data)

    def _flush_and_close(fh: Any) -> None:
        try:
            fh.flush()
            os.fsync(fh.fileno())
        finally:
            fh.close()

    fh: Any = None
    try:
        fh = await anyio.to_thread.run_sync(_open_temp)
        tmp_path = Path(fh.name)
        while True:
            chunk = await upload_file.read(chunk_size)
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise DestiladorError(
                    ErrorCode.PAYLOAD_TOO_LARGE,
                    f"Upload excede o limite máximo de {max_bytes} bytes.",
                    status_code=413,
                )
            if len(head) < head_bytes:
                needed = head_bytes - len(head)
                head.extend(chunk[:needed])
            await anyio.to_thread.run_sync(_write_and_hash, fh, chunk)
        await anyio.to_thread.run_sync(_flush_and_close, fh)
        fh = None
    except Exception:
        if fh is not None:
            await anyio.to_thread.run_sync(fh.close)
        if tmp_path is not None and tmp_path.exists():
            await anyio.to_thread.run_sync(tmp_path.unlink, True)
        raise

    assert tmp_path is not None
    return tmp_path, hasher.hexdigest(), total, bytes(head)


def preflight_check_with_canonical(
    kind: str,
    filename: str | None = None,
    size_bytes: int | None = None,
    language: str = "pt-BR",
    permission_confirmed: bool = False,
    url: str | None = None,
    max_bytes: int = DEFAULT_MAX_UPLOAD_BYTES,
    max_duration_ms: int = DEFAULT_MAX_DURATION_MS,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> tuple[dict[str, Any], str | None]:
    """Executa preflight retornando `(resultado, canonical_url_ou_None)` sem revalidar URL."""
    warnings: list[str] = []
    alternatives: list[str] = []
    supported = True
    requires_asr = False
    ext: str | None = None
    canonical_url: str | None = None

    if not permission_confirmed:
        supported = False
        warnings.append("Confirmação explícita de permissão de uso da fonte é obrigatória.")
        alternatives.append("confirm_permission")

    normalized_kind = kind.strip().lower()
    if normalized_kind in ("url", "rss", "article", "youtube") or url is not None:
        adapter = SupportedUrlAdapter(allowed_hosts=allowed_hosts, resolver=resolver)
        if normalized_kind == "rss":
            adapter_kind = "rss"
        elif normalized_kind == "article":
            adapter_kind = "article"
        elif normalized_kind == "youtube":
            adapter_kind = "youtube"
        else:
            adapter_kind = "url"
        try:
            canonical_url = adapter.classify_and_validate((url or "").strip(), kind=adapter_kind)
        except DestiladorError as exc:
            supported = False
            warnings.append(exc.message)
            alternatives.extend(exc.alternatives or ["upload_file", "upload_subtitle"])
        else:
            path_ext = Path(urlsplit(canonical_url).path).suffix.lower()
            ext = path_ext or None
            if adapter_kind == "youtube":
                requires_asr = False
                warnings.append(
                    "YouTube (somente legendas públicas): legendas serão importadas sem ASR local."
                )
            elif adapter_kind == "article":
                requires_asr = False
                warnings.append(
                    "Artigo web: texto extraído localmente, etapa de ASR será ignorada."
                )
            elif adapter_kind == "youtube":
                requires_asr = False
                warnings.append("YouTube: legendas públicas serão obtidas sem etapa de ASR local.")
            elif adapter_kind == "url" and path_ext in SUBTITLE_EXTENSIONS:
                requires_asr = False
                warnings.append("Legenda fornecida diretamente: etapa de ASR será ignorada.")
            else:
                requires_asr = True
        return (
            {
                "supported": supported,
                "kind": normalized_kind,
                "extension": ext,
                "language": language,
                "warnings": warnings,
                "requires_asr": requires_asr if supported else False,
                "alternatives": list(dict.fromkeys(alternatives)),
                "estimated_cost": 0.0,
                "max_bytes": max_bytes,
                "max_duration_ms": max_duration_ms,
            },
            canonical_url,
        )

    try:
        _, ext = validate_filename_and_extension(filename)
    except DestiladorError as exc:
        supported = False
        warnings.append(exc.message)
        alternatives.extend(["upload_file", "upload_subtitle"])
    else:
        requires_asr = ext in MEDIA_EXTENSIONS
        if ext in SUBTITLE_EXTENSIONS:
            warnings.append("Legenda fornecida diretamente: etapa de ASR será ignorada.")
        elif ext in DOCUMENT_EXTENSIONS:
            warnings.append(
                "Documento fornecido diretamente: extração de texto será feita sem ASR."
            )

    if size_bytes is not None:
        if size_bytes < 0:
            supported = False
            warnings.append("Tamanho de arquivo inválido.")
        elif size_bytes > max_bytes:
            supported = False
            warnings.append(
                f"Arquivo ({size_bytes} bytes) excede o limite máximo ({max_bytes} bytes)."
            )
            alternatives.extend(["compress_media", "split_media", "upload_subtitle"])

    return (
        {
            "supported": supported,
            "kind": normalized_kind,
            "extension": ext,
            "language": language,
            "warnings": warnings,
            "requires_asr": requires_asr,
            "alternatives": list(dict.fromkeys(alternatives)),
            "estimated_cost": 0.0,
            "max_bytes": max_bytes,
            "max_duration_ms": max_duration_ms,
        },
        None,
    )


def preflight_check(
    kind: str,
    filename: str | None = None,
    size_bytes: int | None = None,
    language: str = "pt-BR",
    permission_confirmed: bool = False,
    url: str | None = None,
    max_bytes: int = DEFAULT_MAX_UPLOAD_BYTES,
    max_duration_ms: int = DEFAULT_MAX_DURATION_MS,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> dict[str, Any]:
    """Executa verificação prévia sem download integral de mídia (AC-01)."""
    result, _ = preflight_check_with_canonical(
        kind=kind,
        filename=filename,
        size_bytes=size_bytes,
        language=language,
        permission_confirmed=permission_confirmed,
        url=url,
        max_bytes=max_bytes,
        max_duration_ms=max_duration_ms,
        resolver=resolver,
        allowed_hosts=allowed_hosts,
    )
    return result
