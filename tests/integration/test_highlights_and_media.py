"""Testes de integração para destaques manuais ancorados em segmentos e mídia local."""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import SessionRepository
from services.api.app import create_app
from services.api.config import ApiConfig


def _setup_api(tmp_path: Path) -> tuple[TestClient, Database, BlobStore, dict[str, str]]:
    data_dir = tmp_path / "data"
    cfg = ApiConfig(data_dir=data_dir)
    app = create_app(data_dir=data_dir)
    client = TestClient(app)
    db = Database(cfg.db_path)
    blobs = BlobStore(cfg.data_dir / "blobs")
    session = SessionRepository(db).create_session("test-highlights")
    headers = {"Authorization": f"Bearer {session['token']}"}
    return client, db, blobs, headers


def _seed_source_with_segments(
    db: Database,
    *,
    title: str,
    segments: list[tuple[int, int, str]],
    language: str = "pt-BR",
) -> tuple[str, str, list[str]]:
    source_id = new_uuid()
    transcript_id = new_uuid()
    now = utc_now_iso()
    seg_ids: list[str] = []

    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, duration_ms, language, permission_basis, created_at
            )
            VALUES (?, 'media', ?, ?, ?, 'own_content', ?)
            """,
            (source_id, title, max(e for _, e, _ in segments), language, now),
        )
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, language, content_hash, duration_ms, created_at
            )
            VALUES (?, ?, 'asr', 'small', ?, ?, ?, ?)
            """,
            (
                transcript_id,
                source_id,
                language,
                f"hash-{transcript_id}",
                max(e for _, e, _ in segments),
                now,
            ),
        )
        for ordinal, (start_ms, end_ms, text) in enumerate(segments):
            seg_id = new_uuid()
            seg_ids.append(seg_id)
            conn.execute(
                """
                INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (seg_id, transcript_id, ordinal, start_ms, end_ms, text),
            )
    return source_id, transcript_id, seg_ids


def test_sqlite_trigger_rejects_cross_source_highlight(tmp_path: Path) -> None:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()

    source_a, transcript_a, segs_a = _seed_source_with_segments(
        db, title="Fonte A", segments=[(0, 5000, "Trecho A")]
    )
    source_b, transcript_b, segs_b = _seed_source_with_segments(
        db, title="Fonte B", segments=[(0, 5000, "Trecho B")]
    )

    now = utc_now_iso()
    with pytest.raises(sqlite3.IntegrityError, match="highlight segment does not belong"):
        with db.connect() as conn:
            conn.execute(
                """
                INSERT INTO transcript_highlights (
                    id, source_id, transcript_id, segment_id,
                    start_ms, end_ms, quote, note, created_at
                )
                VALUES (?, ?, ?, ?, 0, 5000, 'Trecho B', NULL, ?)
                """,
                (new_uuid(), source_a, transcript_a, segs_b[0], now),
            )

    with pytest.raises(sqlite3.IntegrityError, match="highlight segment does not belong"):
        with db.connect() as conn:
            conn.execute(
                """
                INSERT INTO transcript_highlights (
                    id, source_id, transcript_id, segment_id,
                    start_ms, end_ms, quote, note, created_at
                )
                VALUES (?, ?, ?, ?, 0, 5000, 'Trecho B', NULL, ?)
                """,
                (new_uuid(), source_a, transcript_b, segs_b[0], now),
            )

    # Inserção válida funciona normalmente
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcript_highlights (
                id, source_id, transcript_id, segment_id,
                start_ms, end_ms, quote, note, created_at
            )
            VALUES (?, ?, ?, ?, 0, 5000, 'Trecho A', 'Nota ok', ?)
            """,
            (new_uuid(), source_a, transcript_a, segs_a[0], now),
        )
        cnt = conn.execute("SELECT COUNT(*) FROM transcript_highlights").fetchone()[0]
        assert cnt == 1


def test_highlights_crud_search_and_purge(tmp_path: Path) -> None:
    client, db, _blobs, headers = _setup_api(tmp_path)

    source_a, _tr_a, segs_a = _seed_source_with_segments(
        db,
        title="Aula de Arquitetura",
        segments=[
            (0, 12_000, "Introdução ao cache distribuído."),
            (15_000, 28_000, "Execute uv run pytest -q antes do deploy."),
        ],
    )
    source_b, _tr_b, segs_b = _seed_source_with_segments(
        db,
        title="Outra Fonte",
        segments=[(0, 8_000, "Segmento de outra fonte.")],
    )

    # 1) POST com segment_id de outra fonte retorna 404 e não insere linha
    bad_res = client.post(
        f"/v1/sources/{source_a}/highlights",
        json={"segment_id": segs_b[0], "note": "Não deveria salvar"},
        headers=headers,
    )
    assert bad_res.status_code == 404
    with db.connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM transcript_highlights").fetchone()[0] == 0

    # 2) POST válido retorna 201 com start_ms, end_ms, formatted_range, quote e note
    create_res = client.post(
        f"/v1/sources/{source_a}/highlights",
        json={
            "segment_id": segs_a[1],
            "note": "Lembrar de validar checklist zanzibar no CI",
        },
        headers=headers,
    )
    assert create_res.status_code == 201
    created = create_res.json()
    assert created["source_id"] == source_a
    assert created["segment_id"] == segs_a[1]
    assert created["start_ms"] == 15_000
    assert created["end_ms"] == 28_000
    assert created["formatted_range"] == "00:15–00:28"
    assert created["quote"] == "Execute uv run pytest -q antes do deploy."
    assert created["note"] == "Lembrar de validar checklist zanzibar no CI"
    highlight_id = created["id"]

    # 3) GET lista o destaque criado
    list_res = client.get(f"/v1/sources/{source_a}/highlights", headers=headers)
    assert list_res.status_code == 200
    listed = list_res.json()
    assert len(listed) == 1
    assert listed[0]["id"] == highlight_id

    # 4) POST /v1/search encontra o destaque por termo da nota com segment_id e timestamps
    search_res = client.post(
        "/v1/search",
        json={"query": "zanzibar"},
        headers=headers,
    )
    assert search_res.status_code == 200
    hits = search_res.json()["hits"]
    assert len(hits) == 1
    hit = hits[0]
    assert hit["entity_type"] == "highlight"
    assert hit["entity_id"] == highlight_id
    assert hit["source_id"] == source_a
    assert hit["segment_id"] == segs_a[1]
    assert hit["start_ms"] == 15_000
    assert hit["end_ms"] == 28_000
    assert hit["formatted_range"] == "00:15–00:28"

    # 5) DELETE remove linha de transcript_highlights e entrada em search_fts
    del_res = client.delete(f"/v1/highlights/{highlight_id}", headers=headers)
    assert del_res.status_code == 200
    assert del_res.json() == {"id": highlight_id, "deleted": True}

    with db.connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM transcript_highlights").fetchone()[0] == 0
        fts_cnt = conn.execute(
            "SELECT COUNT(*) FROM search_fts WHERE entity_type = 'highlight' AND entity_id = ?",
            (highlight_id,),
        ).fetchone()[0]
        assert fts_cnt == 0

    search_after_del = client.post("/v1/search", json={"query": "zanzibar"}, headers=headers)
    assert search_after_del.status_code == 200
    assert search_after_del.json()["hits"] == []

    # 6) Criar novo destaque e verificar purge da fonte remove search_fts
    create_res_2 = client.post(
        f"/v1/sources/{source_b}/highlights",
        json={"segment_id": segs_b[0], "note": "termo exclusivo purgehighlight"},
        headers=headers,
    )
    assert create_res_2.status_code == 201
    purge_res = client.delete(f"/v1/sources/{source_b}", headers=headers)
    assert purge_res.status_code == 202

    search_after_purge = client.post(
        "/v1/search", json={"query": "purgehighlight"}, headers=headers
    )
    assert search_after_purge.status_code == 200
    assert search_after_purge.json()["hits"] == []

    # 7) Notas existentes continuam intactas
    note_res = client.post(
        f"/v1/sources/{source_a}/notes",
        json={"note": "Nota geral da fonte"},
        headers=headers,
    )
    assert note_res.status_code == 201
    notes_list = client.get(f"/v1/sources/{source_a}/notes", headers=headers)
    assert notes_list.status_code == 200
    assert len(notes_list.json()) == 1


def test_source_media_streaming_endpoint(tmp_path: Path) -> None:
    client, db, blobs, headers = _setup_api(tmp_path)

    source_id, _tr_id, _segs = _seed_source_with_segments(
        db,
        title="Podcast Local",
        segments=[(0, 5000, "Olá mundo.")],
    )

    # Sem mídia retida -> 404
    missing_res = client.get(f"/v1/sources/{source_id}/media", headers=headers)
    assert missing_res.status_code == 404

    # Sem autenticação -> 401
    unauth_res = client.get(f"/v1/sources/{source_id}/media")
    assert unauth_res.status_code == 401

    # Persiste blob de áudio retido
    payload = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 32
    sha, rel_path, size_bytes = blobs.put_bytes(payload, ext=".wav")
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO media_assets (
                id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
            )
            VALUES (?, ?, ?, ?, 'audio/wav', ?, 1, ?)
            """,
            (new_uuid(), source_id, sha, rel_path, size_bytes, utc_now_iso()),
        )

    stream_res = client.get(f"/v1/sources/{source_id}/media", headers=headers)
    assert stream_res.status_code == 200
    assert stream_res.headers["content-type"].startswith("audio/wav")
    assert stream_res.content == payload
