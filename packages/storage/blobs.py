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
