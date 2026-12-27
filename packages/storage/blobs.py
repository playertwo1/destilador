"""Armazenamento local de blobs endereçado por hash SHA-256 (§7, §10)."""

import hashlib
import os
import re
import tempfile
from pathlib import Path

from packages.domain.errors import DestiladorError, ErrorCode

_SAFE_EXT_RE = re.compile(r"^\.[A-Za-z0-9]{1,16}$")


class BlobStore:
    """Armazena artefatos binários fora do SQLite com deduplicação e escrita atômica."""

    def __init__(self, root_dir: Path) -> None:
        self.root_dir = Path(root_dir).resolve()
        self.root_dir.mkdir(parents=True, exist_ok=True)

    @staticmethod
    def _normalize_ext(ext: str) -> str:
        if not ext:
            return ""
        candidate = ext if ext.startswith(".") else f".{ext}"
        if not _SAFE_EXT_RE.match(candidate):
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Extensão de blob inválida.",
                status_code=400,
            )
        return candidate.lower()

    def staging_dir(self) -> Path:
        """Retorna e garante diretório de staging no mesmo filesystem de `root_dir`."""
        staging = self.root_dir / "_staging"
        staging.mkdir(parents=True, exist_ok=True)
        return staging

    def put_bytes(self, data: bytes, ext: str = "") -> tuple[str, str, int]:
        """Grava bytes de forma atômica deduplicando por SHA-256.

        Retorna `(sha256, safe_relative_path, size_bytes)`.
        """
        safe_ext = self._normalize_ext(ext)
        digest = hashlib.sha256(data).hexdigest()
        rel_path = f"{digest[:2]}/{digest[2:4]}/{digest}{safe_ext}"
        dest = self.get_path(rel_path)

        if dest.exists():
            return digest, rel_path, len(data)

        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp_path: Path | None = None
        try:
            with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as tmp:
                tmp_path = Path(tmp.name)
                tmp.write(data)
                tmp.flush()
                os.fsync(tmp.fileno())
            os.replace(tmp_path, dest)
            tmp_path = None
        finally:
            if tmp_path is not None and tmp_path.exists():
                tmp_path.unlink(missing_ok=True)

        return digest, rel_path, len(data)

    def put_file(
        self,
        src_path: Path,
        ext: str = "",
        *,
        sha256: str | None = None,
        chunk_size: int = 1024 * 1024,
    ) -> tuple[str, str, int]:
        """Armazena um arquivo em disco no BlobStore em chunks (O(1) RAM) com escrita atômica.

        Retorna `(sha256, safe_relative_path, size_bytes)`.
        """
        safe_ext = self._normalize_ext(ext)
        source = Path(src_path)
        if sha256 is None:
            hasher = hashlib.sha256()
            size_bytes = 0
            with source.open("rb") as fh:
                while True:
                    chunk = fh.read(chunk_size)
                    if not chunk:
                        break
                    hasher.update(chunk)
                    size_bytes += len(chunk)
            digest = hasher.hexdigest()
        else:
            digest = sha256
            size_bytes = source.stat().st_size

        rel_path = f"{digest[:2]}/{digest[2:4]}/{digest}{safe_ext}"
        dest = self.get_path(rel_path)
        if dest.exists():
            return digest, rel_path, size_bytes

        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp_path: Path | None = None
        try:
            with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as tmp:
                tmp_path = Path(tmp.name)
                with source.open("rb") as in_fh:
                    while True:
                        chunk = in_fh.read(chunk_size)
                        if not chunk:
                            break
                        tmp.write(chunk)
                tmp.flush()
                os.fsync(tmp.fileno())
            os.replace(tmp_path, dest)
            tmp_path = None
        finally:
            if tmp_path is not None and tmp_path.exists():
                tmp_path.unlink(missing_ok=True)

        return digest, rel_path, size_bytes

    def promote_staged_file(
        self,
        staged_path: Path,
        *,
        sha256: str,
        ext: str = "",
    ) -> tuple[str, str, int]:
        """Promove um arquivo já gravado em staging para o destino final sem cópia extra.

        Faz fallback automático para `put_file` caso `staged_path` esteja em outro filesystem.
        Retorna `(sha256, safe_relative_path, size_bytes)`.
        """
        safe_ext = self._normalize_ext(ext)
        source = Path(staged_path)
        size_bytes = source.stat().st_size
        rel_path = f"{sha256[:2]}/{sha256[2:4]}/{sha256}{safe_ext}"
        dest = self.get_path(rel_path)

        if dest.exists():
            source.unlink(missing_ok=True)
            return sha256, rel_path, size_bytes

        dest.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.replace(source, dest)
            return sha256, rel_path, size_bytes
        except OSError:
            digest, final_rel, final_size = self.put_file(source, ext=safe_ext, sha256=sha256)
            source.unlink(missing_ok=True)
            return digest, final_rel, final_size

    def get_path(self, safe_relative_path: str) -> Path:
        """Resolve um caminho relativo garantindo contenção estrita em `root_dir`."""
        if not safe_relative_path or "\x00" in safe_relative_path:
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Caminho de blob inválido.",
                status_code=403,
            )
        raw = Path(safe_relative_path)
        if raw.is_absolute():
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Caminho absoluto não é permitido para blobs.",
                status_code=403,
            )
        resolved = (self.root_dir / raw).resolve()
        if resolved == self.root_dir or not resolved.is_relative_to(self.root_dir):
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Tentativa de path traversal bloqueada.",
                status_code=403,
            )
        return resolved

    def delete_if_unreferenced(self, safe_relative_path: str, ref_count: int) -> bool:
        """Remove o blob apenas quando `ref_count == 0`."""
        if ref_count != 0:
            return False
        target = self.get_path(safe_relative_path)
        if not target.exists():
            return False
        target.unlink()
        return True
