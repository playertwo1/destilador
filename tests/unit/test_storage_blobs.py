"""Testes unitários do BlobStore (dedup SHA-256, escrita atômica, traversal e refcount)."""

import hashlib
from pathlib import Path

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.storage.blobs import BlobStore


def test_put_bytes_dedup_and_atomic_write(tmp_path: Path) -> None:
    store = BlobStore(tmp_path / "blobs")
    payload = b"conteudo de teste para deduplicacao"
    expected_sha = hashlib.sha256(payload).hexdigest()

    sha1, rel1, size1 = store.put_bytes(payload, ext=".mp3")
    sha2, rel2, size2 = store.put_bytes(payload, ext="MP3")

    assert sha1 == expected_sha
    assert sha2 == expected_sha
    assert rel1 == rel2
    assert size1 == len(payload)
    assert size2 == len(payload)

    stored_path = store.get_path(rel1)
    assert stored_path.read_bytes() == payload

    # Não deve sobrar arquivo temporário após escrita atômica
    files = [p for p in (tmp_path / "blobs").rglob("*") if p.is_file()]
    assert files == [stored_path]


def test_path_traversal_and_invalid_ext_blocked(tmp_path: Path) -> None:
    store = BlobStore(tmp_path / "blobs")

    for bad_path in ("../secret.txt", "ab/../../secret.txt", str(tmp_path / "abs.bin"), ""):
        with pytest.raises(DestiladorError) as exc_info:
            store.get_path(bad_path)
        assert exc_info.value.code == ErrorCode.FORBIDDEN
        assert exc_info.value.status_code == 403

    with pytest.raises(DestiladorError) as exc_info:
        store.put_bytes(b"abc", ext="../exe")
    assert exc_info.value.code == ErrorCode.VALIDATION_ERROR


def test_delete_only_when_unreferenced(tmp_path: Path) -> None:
    store = BlobStore(tmp_path / "blobs")
    _, rel, _ = store.put_bytes(b"audio-bytes", ext=".wav")
    target = store.get_path(rel)

    assert store.delete_if_unreferenced(rel, ref_count=1) is False
    assert target.exists()

    assert store.delete_if_unreferenced(rel, ref_count=0) is True
    assert not target.exists()

    assert store.delete_if_unreferenced(rel, ref_count=0) is False
