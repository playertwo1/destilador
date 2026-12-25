"""Testes de integração para normalização FFmpeg, ASR janelado e chunking (AC-03/04/08)."""

from __future__ import annotations

import hashlib
import shutil
import wave
from pathlib import Path

import pytest

from packages.providers.asr import (
    AsrSegment,
    FasterWhisperBackend,
    MockAsrBackend,
    compute_windows,
    detect_leading_silence_ms,
    normalize_audio_16k_mono,
    probe_media,
    reconcile_window_segments,
    transcribe_media_windowed,
)
from packages.providers.chunking import chunk_segments, estimate_tokens, persist_chunks
from packages.storage.db import Database
from packages.storage.repositories import SourceRepository

_FIXTURES_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "f0"
_SILENCE_MP3 = _FIXTURES_DIR / "pt_silencio_fronteira.mp3"
_TECH_MP3 = _FIXTURES_DIR / "pt_tecnica.mp3"


def _make_db(tmp_path: Path) -> tuple[Database, str]:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()
    source = SourceRepository(db).create_source(
        kind="local_file",
        title="Fixture ASR",
        permission_basis="own_content",
        language="pt-BR",
    )
    return db, source["id"]


@pytest.mark.skipif(
    shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None,
    reason="ffmpeg/ffprobe indisponíveis no ambiente",
)
def test_normalize_preserves_duration_and_detects_leading_silence(tmp_path: Path) -> None:
    """AC-03/AC-04: normalização preserva relógio (drift 0 ms) e detecta ~3s de silêncio inicial."""
    src_probe = probe_media(_SILENCE_MP3)
    assert src_probe.has_audio is True
    assert src_probe.duration_ms > 30_000

    normalized = normalize_audio_16k_mono(_SILENCE_MP3, tmp_path / "normalized.wav")
    assert normalized.is_file()

    wav_probe = probe_media(normalized)
    assert wav_probe.has_audio is True
    assert wav_probe.sample_rate == 16_000
    assert wav_probe.channels == 1

    duration_drift_ms = abs(wav_probe.duration_ms - src_probe.duration_ms)
    assert duration_drift_ms == 0

    with wave.open(str(normalized), "rb") as wf:
        assert wf.getnchannels() == 1
        assert wf.getsampwidth() == 2
        assert wf.getframerate() == 16_000

    leading_ms = detect_leading_silence_ms(normalized)
    assert abs(leading_ms - 3_000) < 500

    # Verifica que o ASR com âncora falsa em 0 ms é corrigido sem alterar o áudio.
    db, source_id = _make_db(tmp_path)
    backend = MockAsrBackend(
        default_segments=[
            AsrSegment(
                start_ms=0,
                end_ms=13_762,
                text="Este áudio de teste começa com três segundos de silêncio.",
            ),
            AsrSegment(
                start_ms=17_762,
                end_ms=28_242,
                text="Após quatro segundos de pausa no meio do arquivo.",
            ),
        ]
    )
    result = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=_SILENCE_MP3,
        backend=backend,
        language="pt",
    )
    assert result["segment_count"] == 2
    assert abs(result["segments"][0]["start_ms"] - 3_000) < 500
    assert result["segments"][1]["start_ms"] == 17_762


def test_long_audio_windowing_and_boundary_reconciliation() -> None:
    """AC-03: 35 min em 4 janelas (15 s overlap), zero drift acumulado e deduplicação."""
    duration_ms = 35 * 60 * 1000  # 2_100_000 ms
    windows = compute_windows(duration_ms, window_ms=600_000, overlap_ms=15_000)
    assert len(windows) == 4
    assert windows == [
        (0, 600_000),
        (585_000, 1_185_000),
        (1_170_000, 1_770_000),
        (1_755_000, 2_100_000),
    ]

    window_results = [
        (
            0,
            [
                AsrSegment(start_ms=1_000, end_ms=5_000, text="Abertura da aula técnica."),
                AsrSegment(
                    start_ms=588_000,
                    end_ms=596_000,
                    text="Frase de fronteira entre janela um e dois.",
                ),
            ],
        ),
        (
            585_000,
            [
                AsrSegment(
                    start_ms=3_000,
                    end_ms=11_000,
                    text="Frase de fronteira entre janela um e dois.",
                ),
                AsrSegment(
                    start_ms=20_000,
                    end_ms=28_000,
                    text="Conteúdo exclusivo da janela dois.",
                ),
                AsrSegment(
                    start_ms=588_000,
                    end_ms=597_000,
                    text="Transição clara para a terceira janela.",
                ),
            ],
        ),
        (
            1_170_000,
            [
                AsrSegment(
                    start_ms=3_000,
                    end_ms=12_000,
                    text="Transição clara para a terceira janela!",
                ),
                AsrSegment(
                    start_ms=50_000,
                    end_ms=60_000,
                    text="Conteúdo exclusivo da janela três.",
                ),
                AsrSegment(
                    start_ms=586_000,
                    end_ms=595_000,
                    text="Encerramento atravessando a última fronteira.",
                ),
            ],
        ),
        (
            1_755_000,
            [
                AsrSegment(
                    start_ms=1_000,
                    end_ms=10_000,
                    text="Encerramento atravessando a última fronteira.",
                ),
                AsrSegment(
                    start_ms=340_000,
                    end_ms=350_000,  # ultrapassa duration_ms e deve ser truncado para 2_100_000
                    text="Conclusão final do conteúdo.",
                ),
            ],
        ),
    ]

    reconciled = reconcile_window_segments(window_results, duration_ms=duration_ms)
    assert len(reconciled) == 7

    # Verifica zero drift temporal nos timestamps absolutos e respeito aos limites.
    assert reconciled[0].start_ms == 1_000
    assert reconciled[1].start_ms == 588_000
    assert reconciled[2].start_ms == 605_000
    assert reconciled[3].start_ms == 1_173_000
    assert reconciled[4].start_ms == 1_220_000
    assert reconciled[5].start_ms == 1_756_000
    assert reconciled[6].start_ms == 2_095_000
    assert reconciled[6].end_ms == duration_ms

    for idx, seg in enumerate(reconciled):
        assert seg.start_ms >= 0
        assert seg.end_ms > seg.start_ms
        assert seg.end_ms <= duration_ms
        assert seg.text.strip() != ""
        if idx > 0:
            assert seg.start_ms > reconciled[idx - 1].start_ms


@pytest.mark.skipif(
    shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None,
    reason="ffmpeg/ffprobe indisponíveis no ambiente",
)
def test_asr_window_checkpoint_resume_and_reuse_existing(tmp_path: Path) -> None:
    """AC-08: falha após janela 0, retomada na janela 1 sem reprocessar e reuso em seguida."""
    db, source_id = _make_db(tmp_path)
    probe = probe_media(_TECH_MP3)
    window_ms = 12_000
    overlap_ms = 2_000
    windows = compute_windows(probe.duration_ms, window_ms=window_ms, overlap_ms=overlap_ms)
    assert len(windows) >= 3

    checkpoints: list[tuple[int, int, list[AsrSegment]]] = []
    failing_backend = MockAsrBackend(
        segments_by_offset={
            windows[0][0]: [
                AsrSegment(start_ms=500, end_ms=5_000, text="Segmento da janela zero."),
                AsrSegment(start_ms=10_200, end_ms=11_800, text="Ponte janela zero e um."),
            ],
        },
        fail_on_offset=windows[1][0],
    )

    with pytest.raises(RuntimeError, match="Falha simulada"):
        transcribe_media_windowed(
            db=db,
            source_id=source_id,
            audio_path=_TECH_MP3,
            backend=failing_backend,
            language="pt",
            window_ms=window_ms,
            overlap_ms=overlap_ms,
            on_window_done=lambda idx, offset, segs: checkpoints.append((idx, offset, segs)),
        )

    assert [c[0] for c in checkpoints] == [0]
    assert len(failing_backend.calls) == 2

    # Nenhum transcript parcial deve ter sido gravado após a falha.
    with db.connect() as conn:
        count = conn.execute(
            "SELECT COUNT(*) AS cnt FROM transcripts WHERE source_id = ?", (source_id,)
        ).fetchone()["cnt"]
    assert count == 0

    resume_backend = MockAsrBackend(
        segments_by_offset={
            windows[1][0]: [
                AsrSegment(start_ms=200, end_ms=1_800, text="Ponte janela zero e um."),
                AsrSegment(start_ms=3_000, end_ms=9_000, text="Segmento da janela um."),
            ],
            windows[2][0]: [
                AsrSegment(start_ms=1_000, end_ms=6_000, text="Segmento da janela dois."),
            ],
        }
    )

    prior = [(offset, segs) for _idx, offset, segs in checkpoints]
    result = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=_TECH_MP3,
        backend=resume_backend,
        language="pt",
        window_ms=window_ms,
        overlap_ms=overlap_ms,
        start_window_index=1,
        prior_window_results=prior,
    )

    # Janela 0 NÃO foi reprocessada na retomada.
    called_offsets = [c["offset_ms"] for c in resume_backend.calls]
    assert windows[0][0] not in called_offsets
    assert windows[1][0] in called_offsets
    assert windows[2][0] in called_offsets
    assert result["reused"] is False
    assert result["segment_count"] == 4

    # Reutilização de transcrição existente não aciona ASR novamente (AC-02/AC-05).
    no_call_backend = MockAsrBackend()
    reused = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=_TECH_MP3,
        backend=no_call_backend,
        language="pt",
        reuse_existing=True,
    )
    assert reused["reused"] is True
    assert reused["id"] == result["id"]
    assert no_call_backend.calls == []

    # Chunking e persistência atômica no SQLite + verificação FTS5.
    chunks = chunk_segments(
        result["segments"],
        target_tokens=15,
        min_tokens=10,
        max_tokens=20,
        overlap_tokens=5,
    )
    persisted = persist_chunks(db, result["id"], chunks)
    assert len(persisted) == len(chunks)
    assert db.integrity_check() is True

    with db.connect() as conn:
        fts_hits = conn.execute(
            "SELECT COUNT(*) AS cnt FROM search_fts "
            "WHERE source_id = ? AND entity_type = 'segment'",
            (source_id,),
        ).fetchone()["cnt"]
    assert fts_hits == 4


def test_chunk_segments_preserves_all_ids_overlap_and_oversized_segment(tmp_path: Path) -> None:
    """Chunking preserva 100% dos segment_ids, sobreposição e segmentos acima de max_tokens."""
    db, source_id = _make_db(tmp_path)
    segments_data = [
        {"id": f"seg-{i}", "text": " ".join(["palavra"] * 100)}
        for i in range(15)
    ]
    # Segmento gigante > max_tokens (1200) que não deve ser truncado nem descartado.
    oversized_text = " ".join(["gigante"] * 1100)
    assert estimate_tokens(oversized_text) > 1200
    segments_data.append({"id": "seg-oversized", "text": oversized_text})
    segments_data.append({"id": "seg-final", "text": " ".join(["final"] * 50)})

    # Persiste transcript + segments sintéticos para validar FK em persist_chunks.
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            )
            VALUES (
                'tr-1', ?, 'asr', 'mock', '1.0', 'pt', 'hash', 10000, '{}',
                '2026-01-01T00:00:00Z'
            )
            """,
            (source_id,),
        )
        for idx, seg in enumerate(segments_data):
            conn.execute(
                """
                INSERT INTO segments (id, transcript_id, ordinal, start_ms, end_ms, text)
                VALUES (?, 'tr-1', ?, ?, ?, ?)
                """,
                (seg["id"], idx, idx * 100, (idx + 1) * 100, seg["text"]),
            )

    chunks = chunk_segments(
        segments_data,
        target_tokens=1000,
        min_tokens=800,
        max_tokens=1200,
        overlap_tokens=120,
    )
    assert len(chunks) >= 4

    seen_ids = {sid for chunk in chunks for sid in chunk.segment_ids}
    expected_ids = {seg["id"] for seg in segments_data}
    assert seen_ids == expected_ids

    # Verifica sobreposição entre os dois primeiros chunks normais.
    assert set(chunks[0].segment_ids) & set(chunks[1].segment_ids)

    # Verifica que o segmento gigante ficou em chunk dedicado e intacto.
    oversized_chunks = [c for c in chunks if "seg-oversized" in c.segment_ids]
    assert len(oversized_chunks) == 1
    assert oversized_chunks[0].segment_ids == ["seg-oversized"]
    assert oversized_chunks[0].text == oversized_text
    assert oversized_chunks[0].text_hash == hashlib.sha256(
        oversized_text.encode("utf-8")
    ).hexdigest()

    persisted = persist_chunks(db, "tr-1", chunks)
    assert len(persisted) == len(chunks)

    with db.connect() as conn:
        chunk_rows = conn.execute(
            "SELECT id, ordinal, text_hash, token_count FROM chunks "
            "WHERE transcript_id = ? ORDER BY ordinal",
            ("tr-1",),
        ).fetchall()
        map_rows = conn.execute(
            "SELECT chunk_id, segment_id, position FROM chunk_segments"
        ).fetchall()

    assert len(chunk_rows) == len(chunks)
    assert len(map_rows) == sum(len(c.segment_ids) for c in chunks)
    assert db.integrity_check() is True


def test_faster_whisper_backend_pins_cpu_threads_defaults() -> None:
    """Garante os defaults seguros de F0 (cpu_threads=4, num_workers=1) sem importar modelo."""
    backend = FasterWhisperBackend()
    assert backend.device == "cpu"
    assert backend.compute_type == "int8"
    assert backend.cpu_threads == 4
    assert backend.num_workers == 1
