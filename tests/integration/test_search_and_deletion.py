"""Testes de integração de busca FTS5, símbolos, RRF opcional e exclusão segura (AC-10, AC-13)."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.search import purge_deleted_source, search_library, upsert_embedding
from services.api.routes_search import create_search_router


def _make_env(tmp_path: Path) -> tuple[Database, BlobStore, TestClient]:
    db = Database(tmp_path / "destilador.db")
    db.migrate()
    blobs = BlobStore(tmp_path / "blobs")

    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def _handle_err(_request, exc: DestiladorError):
        from fastapi.responses import JSONResponse

        return JSONResponse(
            status_code=exc.status_code,
            content={"error": {"code": str(exc.code), "message": exc.message}},
        )

    def _auth_ok() -> dict[str, str]:
        return {"id": "test-session"}

    app.include_router(create_search_router(db, blobs, _auth_ok))
    client = TestClient(app)
    return db, blobs, client


def _get_lens_id(db: Database, key: str) -> str:
    with db.connect() as conn:
        row = conn.execute("SELECT id FROM lenses WHERE key = ? LIMIT 1", (key,)).fetchone()
        assert row is not None
        return str(row["id"])


def _seed_source_with_segment_and_insight(
    db: Database,
    blobs: BlobStore,
    *,
    title: str,
    language: str,
    segment_text: str,
    start_ms: int = 1000,
    end_ms: int = 5000,
    blob_bytes: bytes | None = None,
    insight_title: str | None = None,
    insight_claim: str | None = None,
    insight_kind: str = "technique",
    insight_status: str = "valid",
    lens_key: str = "technical",
    method: str = "asr",
) -> dict[str, str]:
    now = utc_now_iso()
    source_id = new_uuid()
    transcript_id = new_uuid()
    segment_id = new_uuid()
    lens_id = _get_lens_id(db, lens_key)
    run_id = new_uuid()
    insight_id = new_uuid()

    sha256 = None
    rel_path = None
    if blob_bytes is not None:
        sha256, rel_path, size_bytes = blobs.put_bytes(blob_bytes, ext=".mp3")
    else:
        size_bytes = 0

    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, duration_ms, language, permission_basis, created_at
            ) VALUES (?, 'upload', ?, 60000, ?, 'owned', ?)
            """,
            (source_id, title, language, now),
        )
        conn.execute(
            """
            INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
            VALUES ('source', ?, ?, ?, ?)
            """,
            (source_id, source_id, title, title),
        )

        if sha256 is not None and rel_path is not None:
            conn.execute(
                """
                INSERT INTO media_assets (
                    id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
                ) VALUES (?, ?, ?, ?, 'audio/mpeg', ?, 1, ?)
                """,
                (new_uuid(), source_id, sha256, rel_path, size_bytes, now),
            )

        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, language, content_hash, duration_ms, created_at
            ) VALUES (?, ?, ?, ?, ?, 60000, ?)
            """,
            (transcript_id, source_id, method, language, new_uuid(), now),
        )
        conn.execute(
            """
            INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
            VALUES (?, ?, 0, ?, ?, ?)
            """,
            (segment_id, transcript_id, start_ms, end_ms, segment_text),
        )
        conn.execute(
            """
            INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
            VALUES ('segment', ?, ?, ?, ?)
            """,
            (segment_id, source_id, title, segment_text),
        )

        if insight_title and insight_claim:
            conn.execute(
                """
                INSERT INTO runs (
                    id, source_id, transcript_id, lens_id, lens_version,
                    provider, model, prompt_hash, status, created_at
                ) VALUES (?, ?, ?, ?, 1, 'mock', 'mock-v1', 'hash123', 'succeeded', ?)
                """,
                (run_id, source_id, transcript_id, lens_id, now),
            )
            conn.execute(
                """
                INSERT INTO insights (
                    id, run_id, title, claim, kind, support_kind, relevance, status, created_at
                ) VALUES (?, ?, ?, ?, ?, 'direct', 3, ?, ?)
                """,
                (
                    insight_id,
                    run_id,
                    insight_title,
                    insight_claim,
                    insight_kind,
                    insight_status,
                    now,
                ),
            )
            conn.execute(
                """
                INSERT INTO evidence (insight_id, segment_id, quote, position)
                VALUES (?, ?, ?, 0)
                """,
                (insight_id, segment_id, segment_text),
            )
            conn.execute(
                """
                INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                VALUES ('insight', ?, ?, ?, ?)
                """,
                (insight_id, source_id, insight_title, insight_claim),
            )

    return {
        "source_id": source_id,
        "transcript_id": transcript_id,
        "segment_id": segment_id,
        "insight_id": insight_id,
        "lens_id": lens_id,
        "sha256": sha256 or "",
        "rel_path": rel_path or "",
    }


def test_fts_search_symbols_filters_and_limit_validation(tmp_path: Path) -> None:
    db, blobs, client = _make_env(tmp_path)

    src_cpp = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Compilação moderna",
        language="pt-BR",
        segment_text="Em projetos C++ com Python >= 3.12 execute pytest -q para validar.",
        start_ms=12_000,
        end_ms=18_000,
        insight_title="Validar argumentos com schema",
        insight_claim="Usar validação estrita antes de chamar ferramentas externas.",
        insight_kind="technique",
        lens_key="technical",
    )
    src_en = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Plain C runtime notes",
        language="en",
        segment_text="Standard C runtime without C++ templates or pytest.",
        start_ms=3000,
        end_ms=7000,
        insight_title="Check memory ownership",
        insight_claim="Track allocations carefully across boundaries.",
        insight_kind="caution",
        lens_key="practical",
    )
    # Insight rejeitado nunca deve aparecer mesmo se estiver no FTS
    _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Fonte com insight inválido",
        language="pt-BR",
        segment_text="Texto neutro.",
        insight_title="Alucinação rejeitada",
        insight_claim="Segredo fantasma que não deve ser retornado.",
        insight_kind="technique",
        insight_status="rejected",
        lens_key="technical",
    )

    # Símbolo C++ encontra exatamente o segmento esperado
    resp_cpp = client.post(
        "/v1/search",
        json={"query": "C++", "filters": {"language": "pt-BR", "entity_type": "segment"}},
    )
    assert resp_cpp.status_code == 200
    data_cpp = resp_cpp.json()
    assert data_cpp["search_mode"] == "lexical"
    assert data_cpp["total"] == 1
    hit = data_cpp["hits"][0]
    assert hit["segment_id"] == src_cpp["segment_id"]
    assert hit["start_ms"] == 12_000
    assert hit["end_ms"] == 18_000
    assert hit["formatted_range"] == "00:12–00:18"

    # Comando CLI com flag (-q)
    resp_pytest = client.post("/v1/search", json={"query": "pytest -q"})
    assert resp_pytest.status_code == 200
    pytest_hits = resp_pytest.json()["hits"]
    assert len(pytest_hits) == 1
    assert pytest_hits[0]["segment_id"] == src_cpp["segment_id"]

    # Operador solto/aspas não fechadas não quebram FTS5
    resp_weird = client.post("/v1/search", json={"query": '"validação OR AND NOT'})
    assert resp_weird.status_code == 200

    # Filtros combinados: escopo, lente e kind
    resp_insight = client.post(
        "/v1/search",
        json={
            "query": "validação",
            "scope_source_ids": [src_cpp["source_id"]],
            "filters": {"lens_id": src_cpp["lens_id"], "kind": "technique"},
        },
    )
    assert resp_insight.status_code == 200
    ins_hits = resp_insight.json()["hits"]
    assert len(ins_hits) == 1
    assert ins_hits[0]["entity_id"] == src_cpp["insight_id"]
    assert ins_hits[0]["lens_key"] == "technical"

    # Escopo exclui fonte em inglês
    resp_scope = client.post(
        "/v1/search",
        json={"query": "runtime", "scope_source_ids": [src_cpp["source_id"]]},
    )
    assert resp_scope.status_code == 200
    assert resp_scope.json()["total"] == 0

    # Fonte em inglês é encontrada quando filtrada por language='en'
    resp_en = client.post(
        "/v1/search",
        json={"query": "ownership", "filters": {"language": "en"}},
    )
    assert resp_en.status_code == 200
    assert resp_en.json()["hits"][0]["source_id"] == src_en["source_id"]

    # Insight rejeitado jamais é retornado
    resp_rej = client.post("/v1/search", json={"query": "fantasma"})
    assert resp_rej.status_code == 200
    assert resp_rej.json()["total"] == 0

    # limit > 50 rejeitado com 422
    resp_limit = client.post("/v1/search", json={"query": "C++", "limit": 51})
    assert resp_limit.status_code == 422
    with pytest.raises(DestiladorError) as exc_info:
        search_library(db, "C++", limit=51)
    assert exc_info.value.status_code == 422


def test_vector_fallback_rrf_and_model_isolation(tmp_path: Path) -> None:
    db, blobs, client = _make_env(tmp_path)

    src_a = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Arquitetura SQLite",
        language="pt-BR",
        segment_text="Indexação textual local usando FTS5 e BM25.",
    )
    src_b = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Otimização semântica",
        language="pt-BR",
        segment_text="Recuperação por vizinhos mais próximos em espaço denso.",
    )

    # AC-10: vector_enabled=True sem embeddings -> lexical_fallback
    resp_fallback = client.post(
        "/v1/search",
        json={
            "query": "FTS5",
            "vector_enabled": True,
            "embedding_model_id": "model-missing",
            "query_vector": [1.0, 0.0, 0.0],
        },
    )
    assert resp_fallback.status_code == 200
    fb = resp_fallback.json()
    assert fb["search_mode"] == "lexical_fallback"
    assert len(fb["warnings"]) >= 1
    assert fb["hits"][0]["segment_id"] == src_a["segment_id"]

    # Sem query_vector também cai em lexical_fallback
    resp_no_vec = client.post(
        "/v1/search",
        json={"query": "FTS5", "vector_enabled": True},
    )
    assert resp_no_vec.status_code == 200
    assert resp_no_vec.json()["search_mode"] == "lexical_fallback"

    # Popula vetores em dois modelos distintos (nunca devem misturar espaços vetoriais!)
    upsert_embedding(db, "segment", src_a["segment_id"], "model-v1", [0.8, 0.2, 0.0])
    upsert_embedding(db, "segment", src_b["segment_id"], "model-v1", [1.0, 0.0, 0.0])
    upsert_embedding(db, "segment", src_b["segment_id"], "model-v2", [0.0, 0.0, 1.0, 0.0])

    # Busca híbrida com model-v1 funde lexical (src_a) + vetorial (src_b e src_a) via RRF k=60
    resp_hybrid = client.post(
        "/v1/search",
        json={
            "query": "FTS5",
            "vector_enabled": True,
            "embedding_model_id": "model-v1",
            "query_vector": [1.0, 0.0, 0.0],
        },
    )
    assert resp_hybrid.status_code == 200
    hyb = resp_hybrid.json()
    assert hyb["search_mode"] == "hybrid"
    assert hyb["warnings"] == []
    # Deduplicado por (entity_type, entity_id)
    keys = [(h["entity_type"], h["entity_id"]) for h in hyb["hits"]]
    assert len(keys) == len(set(keys))
    # src_a aparece nos dois canais (lexical rank 1 + vector rank 2)
    src_a_hit = next(h for h in hyb["hits"] if h["entity_id"] == src_a["segment_id"])
    assert src_a_hit["lexical_rank"] == 1
    assert src_a_hit["vector_rank"] == 2
    expected_rrf = round((1.0 / 61.0) + (1.0 / 62.0), 8)
    assert src_a_hit["rrf_score"] == expected_rrf
    # src_b aparece via canal vetorial (rank 1) mesmo sem casar "FTS5"
    assert any(h["entity_id"] == src_b["segment_id"] for h in hyb["hits"])

    # Isolamento estrito de modelo: consultar com model-v1 (dim 3) não toca em model-v2 (dim 4)
    # e consultar com model-v3 inexistente cai em lexical_fallback
    resp_iso = client.post(
        "/v1/search",
        json={
            "query": "FTS5",
            "vector_enabled": True,
            "embedding_model_id": "model-v3",
            "query_vector": [0.0, 0.0, 1.0, 0.0],
        },
    )
    assert resp_iso.status_code == 200
    assert resp_iso.json()["search_mode"] == "lexical_fallback"

    # Consultar com model-v2 (dim 4) encontra apenas src_b no canal vetorial
    resp_v2 = client.post(
        "/v1/search",
        json={
            "query": "FTS5",
            "vector_enabled": True,
            "embedding_model_id": "model-v2",
            "query_vector": [0.0, 0.0, 1.0, 0.0],
        },
    )
    assert resp_v2.status_code == 200
    v2_data = resp_v2.json()
    assert v2_data["search_mode"] == "hybrid"
    v2_vec_hits = [h for h in v2_data["hits"] if h.get("vector_rank") is not None]
    assert [h["entity_id"] for h in v2_vec_hits] == [src_b["segment_id"]]


def test_purge_shared_blob_and_remove_from_fts_and_vectors(tmp_path: Path) -> None:
    """AC-13: blob compartilhado só é apagado quando a última fonte ativa é excluída."""
    db, blobs, client = _make_env(tmp_path)
    shared_audio = b"ID3-shared-fixture-audio-content"

    src_a = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Fonte A compartilhada",
        language="pt-BR",
        segment_text="Termo exclusivo alfa da fonte A com técnica especial.",
        blob_bytes=shared_audio,
        insight_title="Insight A",
        insight_claim="Explicação exclusiva alfa.",
    )
    src_b = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Fonte B compartilhada",
        language="pt-BR",
        segment_text="Termo exclusivo beta da fonte B com técnica especial.",
        blob_bytes=shared_audio,
        insight_title="Insight B",
        insight_claim="Explicação exclusiva beta.",
    )
    assert src_a["sha256"] == src_b["sha256"]
    blob_path = blobs.get_path(src_a["rel_path"])
    assert blob_path.exists()

    upsert_embedding(db, "segment", src_a["segment_id"], "m1", [1.0, 0.0])
    upsert_embedding(db, "insight", src_a["insight_id"], "m1", [1.0, 0.0])
    upsert_embedding(db, "segment", src_b["segment_id"], "m1", [1.0, 0.0])

    # Exclui fonte A via endpoint HTTP
    resp_purge_a = client.post(f"/v1/sources/{src_a['source_id']}/purge")
    assert resp_purge_a.status_code == 200
    purge_a = resp_purge_a.json()
    assert purge_a["deleted"] is True
    assert purge_a["fts_removed"] >= 3
    assert purge_a["embeddings_removed"] == 2
    assert purge_a["blobs_deleted"] == 0
    assert purge_a["blobs_retained_shared"] == 1
    assert blob_path.exists()

    # Fonte A desaparece da busca lexical e vetorial
    resp_search_a = client.post(
        "/v1/search",
        json={
            "query": "alfa",
            "vector_enabled": True,
            "embedding_model_id": "m1",
            "query_vector": [1.0, 0.0],
        },
    )
    assert resp_search_a.status_code == 200
    assert all(h["source_id"] != src_a["source_id"] for h in resp_search_a.json()["hits"])

    # Fonte B continua 100% pesquisável
    resp_search_b = client.post("/v1/search", json={"query": "beta"})
    assert resp_search_b.status_code == 200
    assert any(h["source_id"] == src_b["source_id"] for h in resp_search_b.json()["hits"])

    # Agora exclui fonte B: blob físico finalmente é apagado
    purge_b = purge_deleted_source(db, blobs, src_b["source_id"])
    assert purge_b["deleted"] is True
    assert purge_b["embeddings_removed"] == 1
    assert purge_b["blobs_deleted"] == 1
    assert purge_b["blobs_retained_shared"] == 0
    assert not blob_path.exists()

    # Fonte inexistente retorna 404
    resp_404 = client.post(f"/v1/sources/{new_uuid()}/purge")
    assert resp_404.status_code == 404


def test_purge_handles_windows_permission_error_gracefully_m1(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    db, blobs, client = _make_env(tmp_path)
    seeded = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Blob travado no Windows",
        language="pt-BR",
        segment_text="Conteúdo com arquivo aberto no Windows.",
        blob_bytes=b"locked-media-bytes",
    )

    def _raise_perm(*_args, **_kwargs):
        raise PermissionError("WinError 32: file in use")

    monkeypatch.setattr(blobs, "delete_if_unreferenced", _raise_perm)

    resp = client.post(f"/v1/sources/{seeded['source_id']}/purge")
    assert resp.status_code == 200
    data = resp.json()
    assert data["deleted"] is True
    assert data["blobs_deleted"] == 0
    assert data["blobs_deferred_delete"] == 1
    # DB e FTS continuam limpos mesmo quando o blob não pôde ser apagado
    search_resp = client.post("/v1/search", json={"query": "travado"})
    assert search_resp.status_code == 200
    assert search_resp.json()["hits"] == []


def test_persist_subtitles_and_asr_skip_fts_for_deleted_source_m4(tmp_path: Path) -> None:
    from packages.providers.asr import AsrBackend, AsrSegment, transcribe_media_windowed
    from packages.providers.subtitles import SubtitleSegment, persist_subtitle_transcript

    db, _blobs, _client = _make_env(tmp_path)
    now = utc_now_iso()
    deleted_source_id = new_uuid()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO sources (
                id, kind, title, language, permission_basis, created_at, deleted_at
            )
            VALUES (?, 'audio', 'Fonte já excluída', 'pt-BR', 'own_content', ?, ?)
            """,
            (deleted_source_id, now, now),
        )

    # 1) Legendas em fonte já excluída não inserem em search_fts
    persist_subtitle_transcript(
        db,
        deleted_source_id,
        [SubtitleSegment(ordinal=0, start_ms=0, end_ms=2000, text="Legenda fantasma M4")],
        language="pt-BR",
    )

    # 2) ASR em fonte já excluída não insere em search_fts
    class _DummyAsrBackend(AsrBackend):
        model_name = "dummy-asr"
        model_version = "1.0"

        def transcribe_window(
            self,
            window_wav_path: Path,
            *,
            language: str,
            offset_ms: int,
            window_duration_ms: int,
        ) -> list[AsrSegment]:
            _ = (window_wav_path, language, offset_ms, window_duration_ms)
            return [AsrSegment(start_ms=0, end_ms=1000, text="ASR fantasma M4")]

    import wave

    audio_file = tmp_path / "dummy.wav"
    with wave.open(str(audio_file), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(16000)
        wf.writeframes(b"\x00\x00" * 16000)
    transcribe_media_windowed(
        db,
        deleted_source_id,
        audio_file,
        _DummyAsrBackend(),
        language="pt",
        reuse_existing=False,
    )

    with db.connect() as conn:
        fts_count = conn.execute(
            "SELECT COUNT(*) AS cnt FROM search_fts WHERE source_id = ?",
            (deleted_source_id,),
        ).fetchone()["cnt"]
    assert fts_count == 0


def test_search_scope_source_ids_max_length_500_l3(tmp_path: Path) -> None:
    _db, _blobs, client = _make_env(tmp_path)
    too_many_ids = [new_uuid() for _ in range(501)]
    resp = client.post(
        "/v1/search",
        json={"query": "SQLite", "scope_source_ids": too_many_ids},
    )
    assert resp.status_code == 422


def test_search_language_prefix_and_lens_id_or_key_h2_h3(tmp_path: Path) -> None:
    db, blobs, client = _make_env(tmp_path)
    seeded = _seed_source_with_segment_and_insight(
        db,
        blobs,
        title="Arquitetura em Português",
        language="pt-BR",
        segment_text="Pipeline determinístico com validação estrita.",
        insight_title="Validação determinística",
        insight_claim="Garantir contratos explícitos entre camadas.",
        insight_kind="technique",
        lens_key="technical",
    )

    # Prefixo de idioma 'pt' (e case-insensitive) casa com fonte 'pt-BR'
    resp_lang = client.post(
        "/v1/search",
        json={"query": "determinístico", "filters": {"language": "pt"}},
    )
    assert resp_lang.status_code == 200
    assert resp_lang.json()["total"] >= 1
    assert all(
        h["source_id"] == seeded["source_id"] for h in resp_lang.json()["hits"]
    )

    # lens_id aceita tanto UUID quanto key ('technical')
    resp_uuid = client.post(
        "/v1/search",
        json={"query": "contratos", "filters": {"lens_id": seeded["lens_id"]}},
    )
    assert resp_uuid.status_code == 200
    uuid_hits = resp_uuid.json()["hits"]
    assert len(uuid_hits) == 1
    assert uuid_hits[0]["entity_id"] == seeded["insight_id"]

    resp_key = client.post(
        "/v1/search",
        json={"query": "contratos", "filters": {"lens_id": "technical"}},
    )
    assert resp_key.status_code == 200
    key_hits = resp_key.json()["hits"]
    assert len(key_hits) == 1
    assert key_hits[0]["entity_id"] == seeded["insight_id"]
