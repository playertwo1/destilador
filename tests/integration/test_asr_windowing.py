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


def test_reconcile_whisper_boundary_normalization_and_preserves_unseen_speech() -> None:
    """H6: normaliza FTS-5/BM-25 e prefixo truncado, e NUNCA descarta fala após win_prev_end_ms."""
    duration_ms = 620_000
    bounds = [(0, 600_000), (585_000, 620_000)]
    window_results = [
        (
            0,
            [
                AsrSegment(
                    start_ms=589_000,
                    end_ms=593_500,
                    text="FTS-5 uses the BM-25 ranking function",
                ),
            ],
        ),
        (
            585_000,
            [
                AsrSegment(
                    start_ms=6_000,  # abs 591_000, mid 593_500 > 592_500, starts < 600_000
                    end_ms=11_000,  # abs 596_000
                    text="5 uses the BM25 ranking function to retrieve",
                ),
                AsrSegment(
                    start_ms=15_200,  # abs 600_200 >= 600_000 (win_prev_end_ms)
                    end_ms=18_000,  # abs 603_000
                    text="Não precisa gravar o cache.",
                ),
            ],
        ),
    ]

    # Adiciona frase anterior com as palavras "precisa", "gravar", "cache" para provar que
    # a fala inédita após 600_000 ms NUNCA é descartada mesmo com vocabulário repetido.
    window_results[0][1].insert(
        0,
        AsrSegment(
            start_ms=586_000,
            end_ms=588_500,
            text="Você precisa gravar o cache antes?",
        ),
    )

    reconciled = reconcile_window_segments(
        window_results,
        duration_ms=duration_ms,
        window_bounds=bounds,
    )
    texts = [seg.text for seg in reconciled]
    assert texts == [
        "Você precisa gravar o cache antes?",
        "FTS-5 uses the BM-25 ranking function",
        "to retrieve",
        "Não precisa gravar o cache.",
    ]
    assert reconciled[2].start_ms >= reconciled[1].end_ms
    assert reconciled[3].start_ms == 600_200

    # Também valida palavra truncada >= 4 chars na fronteira ("unita" -> "unitarios").
    trunc_reconciled = reconcile_window_segments(
        [
            (0, [AsrSegment(start_ms=589_000, end_ms=593_000, text="bateria de testes unita")]),
            (585_000, [AsrSegment(start_ms=6_500, end_ms=11_000, text="unitarios da api")]),
        ],
        duration_ms=duration_ms,
        window_bounds=bounds,
    )
    assert [s.text for s in trunc_reconciled] == [
        "bateria de testes unita",
        "da api",
    ]


@pytest.mark.skipif(
    shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None,
    reason="ffmpeg/ffprobe indisponíveis no ambiente",
)
def test_asr_cancellation_on_window_1_stops_and_persists_nothing(tmp_path: Path) -> None:
    """Cancelamento na janela 1 interrompe antes das seguintes e não grava transcrição."""
    db, source_id = _make_db(tmp_path)
    probe = probe_media(_TECH_MP3)
    window_ms = 12_000
    overlap_ms = 2_000
    windows = compute_windows(probe.duration_ms, window_ms=window_ms, overlap_ms=overlap_ms)
    assert len(windows) >= 3

    heartbeats = 0
    canceled_flag = False

    def _hb() -> bool:
        nonlocal heartbeats
        heartbeats += 1
        return True

    def _on_win_done(idx: int, _offset: int, _segs: list[AsrSegment]) -> None:
        nonlocal canceled_flag
        if idx == 0:
            canceled_flag = True

    backend = MockAsrBackend(
        default_segments=[AsrSegment(start_ms=500, end_ms=3_000, text="Fala de janela.")]
    )
    result = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=_TECH_MP3,
        backend=backend,
        language="pt",
        window_ms=window_ms,
        overlap_ms=overlap_ms,
        on_window_done=_on_win_done,
        heartbeat_cb=_hb,
        is_canceled_cb=lambda: canceled_flag,
    )
    assert result["canceled"] is True
    assert result["windows_completed"] == 1
    assert len(backend.calls) == 1
    assert heartbeats >= 2

    with db.connect() as conn:
        cnt = conn.execute(
            "SELECT COUNT(*) AS cnt FROM transcripts WHERE source_id = ?",
            (source_id,),
        ).fetchone()["cnt"]
    assert cnt == 0


def test_asr_start_time_ms_does_not_double_inflate_duration(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """LOW: probe.start_time_ms >= 100 desloca segmentos sem inflar duration_ms duas vezes."""
    from packages.providers import asr as asr_mod
    from packages.providers.asr import MediaProbeInfo

    db, source_id = _make_db(tmp_path)
    fake_audio = tmp_path / "offset.mp3"
    fake_audio.write_bytes(b"ID3" + b"\x00" * 16)

    monkeypatch.setattr(
        asr_mod,
        "probe_media",
        lambda _p: MediaProbeInfo(
            duration_ms=10_000,
            codec="mp3",
            sample_rate=16_000,
            channels=1,
            has_audio=True,
            start_time_ms=4_000,
        ),
    )
    monkeypatch.setattr(
        asr_mod,
        "normalize_audio_16k_mono",
        lambda _src, dst: dst.write_bytes(b"RIFF") or dst,
    )
    monkeypatch.setattr(asr_mod, "detect_leading_silence_ms", lambda _p, **_kw: 0)
    monkeypatch.setattr(
        asr_mod,
        "extract_wav_window",
        lambda _s, d, _a, _b: d.write_bytes(b"R") or d,
    )

    backend = MockAsrBackend(
        default_segments=[AsrSegment(start_ms=1_000, end_ms=5_000, text="Segmento deslocado.")]
    )
    result = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=fake_audio,
        backend=backend,
        language="pt",
    )
    assert result["duration_ms"] == 10_000
    assert result["segments"][0]["start_ms"] == 5_000
    assert result["segments"][0]["end_ms"] == 9_000


def test_reconcile_overlap_never_drops_boundary_speech_across_windows() -> None:
    """HIGH #1: cobertura contínua na sobreposição via start_ms < mid_ms e last_kept_end_ms."""
    bounds = [(0, 600_000), (585_000, 1_185_000)]

    # Caso exato 1: 587.0-598.2s (W0) vs 587.0-597.9s (W1) com mid_ms=592.5s.
    rec1 = reconcile_window_segments(
        [
            (0, [AsrSegment(start_ms=587_000, end_ms=598_200, text="nunca apague o banco")]),
            (585_000, [AsrSegment(start_ms=2_000, end_ms=12_900, text="nunca apague o banco")]),
        ],
        duration_ms=1_185_000,
        window_bounds=bounds,
    )
    assert len(rec1) == 1
    assert rec1[0].text == "nunca apague o banco"
    assert rec1[0].start_ms == 587_000
    assert rec1[0].end_ms == 598_200

    # Caso exato 2: 587-600s (W0) vs 585-599.5s (W1) + fala contínua na W1.
    rec2 = reconcile_window_segments(
        [
            (
                0,
                [
                    AsrSegment(
                        start_ms=587_000,
                        end_ms=600_000,
                        text="nunca apague o banco em producao",
                    )
                ],
            ),
            (
                585_000,
                [
                    AsrSegment(
                        start_ms=0,
                        end_ms=14_500,
                        text="nunca apague o banco em producao",
                    ),
                    AsrSegment(
                        start_ms=15_000,
                        end_ms=20_000,
                        text="sempre mantenha backup validado",
                    ),
                ],
            ),
        ],
        duration_ms=1_185_000,
        window_bounds=bounds,
    )
    assert [(s.text, s.start_ms, s.end_ms) for s in rec2] == [
        ("nunca apague o banco em producao", 587_000, 600_000),
        ("sempre mantenha backup validado", 600_000, 605_000),
    ]

    # Caso 3: segmento na W1 cruza last_kept_end_ms -> remove só prefixo coberto e ajusta start_ms.
    rec3 = reconcile_window_segments(
        [
            (0, [AsrSegment(start_ms=587_000, end_ms=598_200, text="nunca apague o banco")]),
            (
                585_000,
                [
                    AsrSegment(
                        start_ms=2_000,
                        end_ms=16_000,
                        text="nunca apague o banco antes do backup",
                    )
                ],
            ),
        ],
        duration_ms=1_185_000,
        window_bounds=bounds,
    )
    assert [(s.text, s.start_ms, s.end_ms) for s in rec3] == [
        ("nunca apague o banco", 587_000, 598_200),
        ("antes do backup", 598_200, 601_000),
    ]


def test_reconcile_never_deduplicates_after_prev_win_end() -> None:
    """HIGH #2: fala com start_ms >= prev_win_end_ms NUNCA é descartada por similaridade."""
    bounds = [(0, 600_000), (585_000, 620_000)]

    # Caso entre janelas: W0 termina em 599.8s, W1 começa em 600.1s (>= prev_win_end=600.0s).
    rec_cross = reconcile_window_segments(
        [
            (
                0,
                [
                    AsrSegment(
                        start_ms=590_000,
                        end_ms=599_800,
                        text="abra a porta 8080 no firewall",
                    )
                ],
            ),
            (
                585_000,
                [
                    AsrSegment(
                        start_ms=15_100,  # abs 600_100 >= 600_000
                        end_ms=18_000,
                        text="abra a porta 8081 no firewall",
                    )
                ],
            ),
        ],
        duration_ms=620_000,
        window_bounds=bounds,
    )
    assert [s.text for s in rec_cross] == [
        "abra a porta 8080 no firewall",
        "abra a porta 8081 no firewall",
    ]
    assert rec_cross[1].start_ms == 600_100

    # Caso também quando 599.8s foi capturado na W1 junto com 600.1s (mesma janela).
    rec_same_win = reconcile_window_segments(
        [
            (
                0,
                [
                    AsrSegment(
                        start_ms=599_800,
                        end_ms=600_000,
                        text="abra a porta 8080 no firewall",
                    )
                ],
            ),
            (
                585_000,
                [
                    AsrSegment(
                        start_ms=14_800,  # abs 599_800
                        end_ms=15_000,
                        text="abra a porta 8080 no firewall",
                    ),
                    AsrSegment(
                        start_ms=15_100,  # abs 600_100
                        end_ms=18_000,
                        text="abra a porta 8081 no firewall",
                    ),
                ],
            ),
        ],
        duration_ms=620_000,
        window_bounds=bounds,
    )
    assert [s.text for s in rec_same_win] == [
        "abra a porta 8080 no firewall",
        "abra a porta 8081 no firewall",
    ]


def test_asr_heartbeat_false_aborts_with_lease_lost_and_persists_nothing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """MEDIUM #6: heartbeat_cb retornando False aborta imediatamente sem gravar no DB."""
    import time

    from packages.providers import asr as asr_mod
    from packages.providers.asr import MediaProbeInfo

    db, source_id = _make_db(tmp_path)
    fake_audio = tmp_path / "lease_loss.mp3"
    fake_audio.write_bytes(b"ID3" + b"\x00" * 16)

    monkeypatch.setattr(
        asr_mod,
        "probe_media",
        lambda _p: MediaProbeInfo(
            duration_ms=25_000,
            codec="mp3",
            sample_rate=16_000,
            channels=1,
            has_audio=True,
        ),
    )
    monkeypatch.setattr(
        asr_mod,
        "normalize_audio_16k_mono",
        lambda _src, dst: dst.write_bytes(b"RIFF") or dst,
    )
    monkeypatch.setattr(asr_mod, "detect_leading_silence_ms", lambda _p, **_kw: 0)
    monkeypatch.setattr(
        asr_mod,
        "extract_wav_window",
        lambda _s, d, _a, _b: d.write_bytes(b"R") or d,
    )

    # 1) heartbeat_cb retorna False entre janelas (na entrada da janela 1).
    hb_calls = 0

    def _hb_lose_on_win1() -> bool:
        nonlocal hb_calls
        hb_calls += 1
        return hb_calls <= 2  # True antes e depois da janela 0; False na janela 1

    backend = MockAsrBackend(
        default_segments=[AsrSegment(start_ms=100, end_ms=2_000, text="Janela ok.")]
    )
    res_inter = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=fake_audio,
        backend=backend,
        language="pt",
        window_ms=12_000,
        overlap_ms=2_000,
        heartbeat_cb=_hb_lose_on_win1,
    )
    assert res_inter == {"canceled": True, "lease_lost": True, "windows_completed": 1}
    assert len(backend.calls) == 1

    # 2) Thread daemon de heartbeat retorna False durante transcribe_window.
    monkeypatch.setattr(asr_mod, "_HEARTBEAT_INTERVAL_SECONDS", 0.01)
    daemon_hb_calls = 0

    def _hb_lose_in_thread() -> bool:
        nonlocal daemon_hb_calls
        daemon_hb_calls += 1
        return daemon_hb_calls == 1  # True na checagem inicial; False no _hb_loop

    class _SlowBackend:
        model_name = "slow-mock"
        model_version = "1.0"

        def transcribe_window(
            self,
            wav_path: Path,
            *,
            language: str = "pt",
            offset_ms: int = 0,
            window_duration_ms: int | None = None,
        ) -> list[AsrSegment]:
            del wav_path, language, offset_ms, window_duration_ms
            time.sleep(0.06)
            return [AsrSegment(start_ms=100, end_ms=2_000, text="Janela interrompida.")]

    res_thread = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=fake_audio,
        backend=_SlowBackend(),
        language="pt",
        window_ms=12_000,
        overlap_ms=2_000,
        heartbeat_cb=_hb_lose_in_thread,
    )
    assert res_thread == {"canceled": True, "lease_lost": True, "windows_completed": 0}

    with db.connect() as conn:
        cnt = conn.execute(
            "SELECT COUNT(*) AS cnt FROM transcripts WHERE source_id = ?",
            (source_id,),
        ).fetchone()["cnt"]
    assert cnt == 0


def test_reconcile_preserves_similar_non_overlapping_pairs_in_overlap_zone() -> None:
    """Regressão r4: falas parecidas em sequência na zona de sobreposição não somem."""
    duration_ms = 1_200_000
    windows = [(0, 600_000), (585_000, 1_200_000)]

    pairs = [
        ("abra a porta 8080 no firewall", "abra a porta 8081 no firewall"),
        (
            "habilite o log de auditoria no servidor",
            "desabilite o log de auditoria no servidor",
        ),
        ("compile o modulo em C++", "compile o modulo em C#"),
    ]

    for first, second in pairs:
        w0 = [
            AsrSegment(start_ms=589_000, end_ms=593_000, text=first),
            AsrSegment(start_ms=593_200, end_ms=597_000, text=second),
        ]
        w1 = [
            AsrSegment(start_ms=4_000, end_ms=8_000, text=first),
            AsrSegment(start_ms=8_200, end_ms=12_000, text=second),
        ]
        reconciled = reconcile_window_segments(
            [(0, w0), (585_000, w1)],
            duration_ms=duration_ms,
            window_bounds=windows,
        )
        texts = [seg.text for seg in reconciled]
        assert first in texts, f"Primeira fala perdida: {texts}"
        assert second in texts, f"Segunda fala perdida: {texts}"
        assert len(texts) == 2, f"Duplicacao inesperada: {texts}"


def test_reconcile_small_overlap_preserves_distinct_similar_pairs() -> None:
    """Regressão r5: sobreposição pequena (1 ms e 200 ms) não corta falas distintas."""
    duration_ms = 1_200_000
    windows = [(0, 600_000), (585_000, 1_200_000)]

    pairs = [
        ("abra a porta 8080 no firewall", "abra a porta 8081 no firewall"),
        (
            "habilite o log de auditoria no servidor",
            "desabilite o log de auditoria no servidor",
        ),
        ("compile o modulo em C++", "compile o modulo em C#"),
    ]

    for overlap_ms in (1, 200):
        for first, second in pairs:
            w0 = [
                AsrSegment(start_ms=589_000, end_ms=593_000, text=first),
            ]
            # Segunda fala começa após o ponto médio (592.5s), com pequena sobreposição
            w1 = [
                AsrSegment(start_ms=4_000, end_ms=8_000, text=first),
                AsrSegment(
                    start_ms=8_000 - overlap_ms,
                    end_ms=12_000 - overlap_ms,
                    text=second,
                ),
            ]
            reconciled = reconcile_window_segments(
                [(0, w0), (585_000, w1)],
                duration_ms=duration_ms,
                window_bounds=windows,
            )
            texts = [seg.text for seg in reconciled]
            assert first in texts, f"overlap={overlap_ms}ms perdeu 1a: {texts}"
            assert second in texts, f"overlap={overlap_ms}ms perdeu 2a: {texts}"
            assert len(texts) == 2, f"overlap={overlap_ms}ms duplicou: {texts}"

    # Regressão r6: corte de 1 palavra (regra 3) não atua com sobreposição pequena
    single_word_pairs = [
        ("isso nao se faz nunca", "nunca apague o banco"),
        ("abra a porta", "portanto feche o firewall"),
        ("reinicie o servidor", "servidor de backup fica ligado"),
        ("ative o modo", "modo"),
    ]
    for overlap_ms in (1, 200):
        for first, second in single_word_pairs:
            w0 = [AsrSegment(start_ms=589_000, end_ms=593_000, text=first)]
            w1 = [
                AsrSegment(start_ms=4_000, end_ms=8_000, text=first),
                AsrSegment(
                    start_ms=8_000 - overlap_ms,
                    end_ms=12_000 - overlap_ms,
                    text=second,
                ),
            ]
            reconciled = reconcile_window_segments(
                [(0, w0), (585_000, w1)],
                duration_ms=duration_ms,
                window_bounds=windows,
            )
            texts = [seg.text for seg in reconciled]
            assert first in texts, f"r6 overlap={overlap_ms}ms perdeu 1a: {texts}"
            assert second in texts, f"r6 overlap={overlap_ms}ms perdeu 2a: {texts}"
            assert len(texts) == 2, f"r6 overlap={overlap_ms}ms duplicou: {texts}"
