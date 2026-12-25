"""Testes de regressão E2E do worker e correções H1/H2/H3/H6/H7/M1..M4/M10/M11."""

from __future__ import annotations

import json
import shutil
import subprocess
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.lenses import (
    ExtractedInsightDraft,
    InsightKind,
    LensExtractionOutput,
    SupportKind,
)
from packages.domain.models import new_uuid, utc_now_iso
from packages.providers.asr import (
    DEFAULT_FFMPEG_TIMEOUT_SECONDS,
    AsrSegment,
    FasterWhisperBackend,
    MockAsrBackend,
    normalize_audio_16k_mono,
    normalize_whisper_language,
    probe_media,
    reconcile_window_segments,
    transcribe_media_windowed,
)
from packages.providers.llm import LlmResponse, MockLlmAdapter
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.jobs import JobRepository
from packages.storage.repositories import SourceRepository
from services.worker import main as worker_main_mod
from services.worker.engine import StageContext, WorkerEngine
from services.worker.extractor import extract_lenses_for_transcript

_FIXTURES_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "f0"
_TECH_MP3 = _FIXTURES_DIR / "pt_tecnica.mp3"


def _make_data_dir(tmp_path: Path) -> tuple[Path, Database]:
    data_dir = tmp_path / "data"
    data_dir.mkdir(parents=True, exist_ok=True)
    db = Database(data_dir / "destilador.db")
    db.migrate()
    return data_dir, db


def _seed_source(db: Database, *, language: str = "pt-BR") -> str:
    source = SourceRepository(db).create_source(
        kind="local_file",
        title="Fonte E2E Teste",
        permission_basis="own_content",
        language=language,
    )
    return source["id"]


def _seed_media_asset(data_dir: Path, db: Database, source_id: str, media_path: Path) -> str:
    store = BlobStore(data_dir / "blobs")
    raw = media_path.read_bytes()
    sha256, rel_path, size_bytes = store.put_bytes(raw, ext=media_path.suffix)
    asset_id = new_uuid()
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO media_assets (
                id, source_id, sha256, safe_relative_path, mime, bytes, retained, created_at
            )
            VALUES (?, ?, ?, ?, 'audio/mpeg', ?, 1, ?)
            """,
            (asset_id, source_id, sha256, rel_path, size_bytes, utc_now_iso()),
        )
    return asset_id


def _seed_transcript_with_segments(
    db: Database,
    source_id: str,
    segments: list[tuple[int, int, str]] | None = None,
) -> tuple[str, list[str]]:
    tid = new_uuid()
    segs = segments or [
        (1_000, 5_000, "Validar schema antes de gravar no banco local."),
        (6_000, 12_000, "Executar pytest e ruff para validar contratos."),
    ]
    duration_ms = max(end for _, end, _ in segs)
    seg_ids: list[str] = []
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            )
            VALUES (?, ?, 'asr', 'mock', '1.0', 'pt-BR', ?, ?, '{}', ?)
            """,
            (tid, source_id, new_uuid(), duration_ms, utc_now_iso()),
        )
        for ordinal, (start_ms, end_ms, text) in enumerate(segs):
            sid = new_uuid()
            seg_ids.append(sid)
            conn.execute(
                """
                INSERT INTO segments (
                    id, transcript_id, ordinal, start_ms, end_ms, text, speaker, word_times_json
                )
                VALUES (?, ?, ?, ?, ?, ?, NULL, NULL)
                """,
                (sid, tid, ordinal, start_ms, end_ms, text),
            )
    return tid, seg_ids


@pytest.mark.skipif(
    shutil.which("ffmpeg") is None or shutil.which("ffprobe") is None,
    reason="ffmpeg/ffprobe indisponíveis no ambiente",
)
def test_h1_full_distill_pipeline_with_mp3_and_mock_adapters(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    data_dir, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db, language="pt-BR")
    _seed_media_asset(data_dir, db, source_id, _TECH_MP3)

    monkeypatch.setenv("DESTILADOR_ASR_BACKEND", "mock")
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")

    job, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"]},
        idempotency_key="h1-mp3-e2e",
    )

    engine = WorkerEngine(
        db=db,
        stage_handlers=worker_main_mod.build_stage_handlers(db, data_dir),
    )
    done = engine.run_once(worker_id="worker-h1")
    assert done is not None
    assert done["id"] == job["id"]
    assert done["state"] == "succeeded"

    with db.connect() as conn:
        tr_cnt = conn.execute(
            "SELECT COUNT(*) FROM transcripts WHERE source_id = ?", (source_id,)
        ).fetchone()[0]
        seg_cnt = conn.execute(
            """
            SELECT COUNT(*) FROM segments s
            JOIN transcripts t ON t.id = s.transcript_id
            WHERE t.source_id = ?
            """,
            (source_id,),
        ).fetchone()[0]
        chunk_cnt = conn.execute(
            """
            SELECT COUNT(*) FROM chunks c
            JOIN transcripts t ON t.id = c.transcript_id
            WHERE t.source_id = ?
            """,
            (source_id,),
        ).fetchone()[0]
        run_cnt = conn.execute(
            "SELECT COUNT(*) FROM runs WHERE source_id = ? AND status = 'succeeded'",
            (source_id,),
        ).fetchone()[0]
        ins_cnt = conn.execute(
            """
            SELECT COUNT(*) FROM insights i
            JOIN runs r ON r.id = i.run_id
            WHERE r.source_id = ? AND i.status = 'valid'
            """,
            (source_id,),
        ).fetchone()[0]

    assert tr_cnt == 1
    assert seg_cnt >= 1
    assert chunk_cnt >= 1
    assert run_cnt == 1
    assert ins_cnt >= 1


def test_h1_source_without_media_or_transcript_fails_explicitly(tmp_path: Path) -> None:
    data_dir, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    job, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"]},
        idempotency_key="h1-no-media",
    )

    engine = WorkerEngine(
        db=db,
        stage_handlers=worker_main_mod.build_stage_handlers(db, data_dir),
    )
    done = engine.run_once(worker_id="worker-empty")
    assert done is not None
    assert done["id"] == job["id"]
    assert done["state"] == "failed"
    assert done["error_code"] == ErrorCode.NOT_FOUND.value

    # Extracting handler isolado também deve falhar explicitamente sem transcrição.
    extract_handler = worker_main_mod._build_extracting_handler(db)
    fake_ctx = StageContext(
        job=done,
        job_id=done["id"],
        source_id=source_id,
        params={},
        checkpoint={},
        temp_dir=tmp_path,
        save_checkpoint=lambda *a, **kw: done,
        heartbeat=lambda: True,
        is_canceled=lambda: False,
    )
    with pytest.raises(DestiladorError) as exc_info:
        extract_handler(fake_ctx)
    assert exc_info.value.code == ErrorCode.NOT_FOUND


def test_h2_worker_uses_destilador_data_dir_env(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    custom_dir = tmp_path / "custom_env_data"
    custom_dir.mkdir(parents=True)
    db = Database(custom_dir / "destilador.db")
    db.migrate()
    source_id = _seed_source(db)
    _seed_transcript_with_segments(db, source_id)
    job, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"]},
        idempotency_key="h2-env-dir",
    )

    monkeypatch.setenv("DESTILADOR_DATA_DIR", str(custom_dir))
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "mock")

    parsed = worker_main_mod.build_parser().parse_args([])
    assert parsed.data_dir == custom_dir

    assert worker_main_mod.main(["--once", "--worker-id", "w-env"]) == 0
    finished = JobRepository(db).get_job(job["id"])
    assert finished is not None
    assert finished["state"] == "succeeded"


def test_h7_run_ps1_has_ephemeral_token_no_access_log_and_worker() -> None:
    run_ps1 = Path(__file__).resolve().parents[2] / "scripts" / "run.ps1"
    content = run_ps1.read_text(encoding="utf-8")
    assert "DESTILADOR_BOOTSTRAP_TOKEN" in content
    assert "RandomNumberGenerator" in content
    assert "--no-access-log" in content
    assert "services.worker.main" in content
    assert "$CheckOnly" in content
    assert "finally" in content


def test_m11_faster_whisper_normalizes_language_code(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert normalize_whisper_language("pt-BR") == "pt"
    assert normalize_whisper_language("pt_BR") == "pt"
    assert normalize_whisper_language("en-US") == "en"
    assert normalize_whisper_language("  ES-419 ") == "es"
    assert normalize_whisper_language("") is None

    captured: dict[str, Any] = {}

    class _FakeModel:
        def transcribe(self, audio: Any, *, language: str | None, vad_filter: bool):
            captured["language"] = language
            captured["vad_filter"] = vad_filter
            return [SimpleNamespace(start=0.5, end=2.0, text="Olá mundo")], {}

    backend = FasterWhisperBackend(model_size="tiny")
    backend._model = _FakeModel()
    monkeypatch.setattr(FasterWhisperBackend, "_load_wav_float32", staticmethod(lambda _p: [0.0]))

    segs = backend.transcribe_window(tmp_path / "dummy.wav", language="pt-BR")
    assert captured["language"] == "pt"
    assert len(segs) == 1
    assert segs[0].text == "Olá mundo"


def test_m10_ffmpeg_timeout_and_ffprobe_start_time_offset(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    dummy = tmp_path / "sample.mp3"
    dummy.write_bytes(b"fake")
    recorded_timeouts: list[int | None] = []

    def _fake_run(cmd: list[str], **kwargs: Any) -> subprocess.CompletedProcess[str]:
        recorded_timeouts.append(kwargs.get("timeout"))
        if "ffprobe" in cmd[0]:
            payload = {
                "format": {"duration": "10.0", "start_time": "2.5"},
                "streams": [
                    {
                        "codec_type": "audio",
                        "codec_name": "mp3",
                        "sample_rate": "44100",
                        "channels": 1,
                        "start_time": "2.5",
                    }
                ],
            }
            return subprocess.CompletedProcess(cmd, 0, stdout=json.dumps(payload), stderr="")
        out_path = Path(cmd[-1])
        out_path.write_bytes(b"wav")
        return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

    monkeypatch.setattr(shutil, "which", lambda name: f"/usr/bin/{name}")
    monkeypatch.setattr(subprocess, "run", _fake_run)

    probe = probe_media(dummy)
    assert probe.start_time_ms == 2500
    assert recorded_timeouts[0] == DEFAULT_FFMPEG_TIMEOUT_SECONDS

    normalize_audio_16k_mono(dummy, tmp_path / "out.wav")
    assert recorded_timeouts[1] == DEFAULT_FFMPEG_TIMEOUT_SECONDS

    # Verifica que start_time > 0 é somado aos timestamps finais da transcrição.
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    monkeypatch.setattr(
        "packages.providers.asr.detect_leading_silence_ms",
        lambda *_a, **_kw: 0,
    )
    monkeypatch.setattr(
        "packages.providers.asr.extract_wav_window",
        lambda _src, dst, _s, _e: Path(dst),
    )
    mock_asr = MockAsrBackend(
        default_segments=[AsrSegment(start_ms=100, end_ms=2_100, text="Trecho deslocado.")]
    )
    res = transcribe_media_windowed(
        db=db,
        source_id=source_id,
        audio_path=dummy,
        backend=mock_asr,
        language="pt-BR",
    )
    assert res["segments"][0]["start_ms"] == 2_600
    assert res["segments"][0]["end_ms"] == 4_600


def test_h3_crash_on_second_lens_resumes_without_duplicating_first_and_cleans_orphan(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    data_dir, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    _seed_transcript_with_segments(db, source_id)
    job, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lens_keys": ["technical", "practical"]},
        idempotency_key="h3-resume-lenses",
    )

    crashed_once = False
    llm_calls_by_lens: dict[str, int] = {"technical": 0, "practical": 0}

    class _CrashOnSecondLensLlm:
        provider_name = "mock"
        model_name = "mock-h3"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            nonlocal crashed_once
            del schema
            lens_key = "practical" if "lens_key: practical" in user_prompt else "technical"
            llm_calls_by_lens[lens_key] += 1
            if lens_key == "practical" and not crashed_once:
                crashed_once = True
                raise SystemExit("crash mid 2nd lens")
            return MockLlmAdapter(mode="valid").generate_json(system_prompt, user_prompt)

    monkeypatch.setattr(worker_main_mod, "_build_llm_adapter", _CrashOnSecondLensLlm)
    engine = WorkerEngine(
        db=db,
        stage_handlers=worker_main_mod.build_stage_handlers(db, data_dir),
    )

    with pytest.raises(SystemExit):
        engine.run_once(worker_id="w1")

    with db.connect() as conn:
        running_before = conn.execute(
            "SELECT COUNT(*) FROM runs WHERE status = 'running'"
        ).fetchone()[0]
    assert running_before == 1

    # Expira lease para que w2 retome o job.
    expired_ts = (datetime.now(UTC) - timedelta(seconds=60)).isoformat().replace("+00:00", "Z")
    with db.connect() as conn:
        conn.execute("UPDATE jobs SET lease_until = ? WHERE id = ?", (expired_ts, job["id"]))

    finished = engine.run_once(worker_id="w2")
    assert finished is not None
    assert finished["state"] == "succeeded"
    assert llm_calls_by_lens["technical"] == 1
    assert llm_calls_by_lens["practical"] == 2

    with db.connect() as conn:
        tech_runs = conn.execute(
            """
            SELECT r.status FROM runs r
            JOIN lenses l ON l.id = r.lens_id
            WHERE l.key = 'technical'
            """
        ).fetchall()
        prac_runs = conn.execute(
            """
            SELECT r.status FROM runs r
            JOIN lenses l ON l.id = r.lens_id
            WHERE l.key = 'practical'
            ORDER BY r.created_at ASC
            """
        ).fetchall()
        running_after = conn.execute(
            "SELECT COUNT(*) FROM runs WHERE status = 'running'"
        ).fetchone()[0]
        dup_insights = conn.execute(
            """
            SELECT r.lens_id, i.title, COUNT(*) AS cnt
            FROM insights i
            JOIN runs r ON r.id = i.run_id
            WHERE i.status = 'valid'
            GROUP BY r.lens_id, i.title
            HAVING cnt > 1
            """
        ).fetchall()

    assert [r["status"] for r in tech_runs] == ["succeeded"]
    assert sorted(r["status"] for r in prac_runs) == ["failed", "succeeded"]
    assert running_after == 0
    assert dup_insights == []


def test_m1_m2_lease_owner_terminal_guard_and_max_attempts(tmp_path: Path) -> None:
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    repo = JobRepository(db)

    # M1: lease_owner e recusa de atualização por outro worker ou estado terminal.
    job1, _ = repo.enqueue_job(source_id, "distill", {}, "m1-lease-test")
    acquired = repo.acquire_next_job(worker_id="owner-a", lease_seconds=30)
    assert acquired is not None
    assert acquired["lease_owner"] == "owner-a"

    assert repo.heartbeat(job1["id"], worker_id="owner-a") is True
    assert repo.heartbeat(job1["id"], worker_id="intruder-b") is False

    saved_bad = repo.save_checkpoint(
        job1["id"],
        "extracting",
        3,
        5,
        {"hack": True},
        worker_id="intruder-b",
    )
    assert saved_bad["stage"] == "queued"
    assert "hack" not in saved_bad["checkpoint"]

    saved_ok = repo.save_checkpoint(
        job1["id"],
        "extracting",
        3,
        5,
        {"ok": True},
        worker_id="owner-a",
    )
    assert saved_ok["stage"] == "extracting"
    assert saved_ok["checkpoint"]["ok"] is True

    done = repo.complete_job(job1["id"], final_state="succeeded", worker_id="owner-a")
    assert done["state"] == "succeeded"

    # Terminal recusa heartbeat e save_checkpoint mesmo para o owner original.
    assert repo.heartbeat(job1["id"], worker_id="owner-a") is False
    after_terminal = repo.save_checkpoint(
        job1["id"],
        "ingesting",
        1,
        5,
        {"regressed": True},
        worker_id="owner-a",
    )
    assert after_terminal["state"] == "succeeded"
    assert "regressed" not in after_terminal["checkpoint"]

    # M2: job que derruba worker 3x vai para failed com MAX_ATTEMPTS_EXCEEDED.
    job2, _ = repo.enqueue_job(source_id, "distill", {}, "m2-crash-loop")
    expired_ts = (datetime.now(UTC) - timedelta(seconds=60)).isoformat().replace("+00:00", "Z")
    for expected_attempt in (1, 2, 3):
        got = repo.acquire_next_job(worker_id=f"w-{expected_attempt}", max_attempts=3)
        assert got is not None
        assert got["id"] == job2["id"]
        assert got["attempts"] == expected_attempt
        repo.save_checkpoint(
            job2["id"],
            "extracting",
            3,
            5,
            worker_id=f"w-{expected_attempt}",
        )
        with db.connect() as conn:
            conn.execute("UPDATE jobs SET lease_until = ? WHERE id = ?", (expired_ts, job2["id"]))

    # 4ª tentativa não readquire e marca como failed MAX_ATTEMPTS_EXCEEDED.
    assert repo.acquire_next_job(worker_id="w-4", max_attempts=3) is None
    final_job2 = repo.get_job(job2["id"])
    assert final_job2 is not None
    assert final_job2["state"] == "failed"
    assert final_job2["error_code"] == "MAX_ATTEMPTS_EXCEEDED"
    assert final_job2["lease_until"] is None
    assert final_job2["can_retry"] is False


def test_m3_m4_transient_retry_and_cross_chunk_consolidation(tmp_path: Path) -> None:
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    # 2 chunks garantidos: textos grandes separados em 2 segmentos > 1200 tokens.
    big_text_1 = " ".join(["schema"] * 1100)
    big_text_2 = " ".join(["pytest"] * 1100)
    tid, seg_ids = _seed_transcript_with_segments(
        db,
        source_id,
        segments=[
            (0, 10_000, big_text_1),
            (10_000, 20_000, big_text_2),
        ],
    )

    calls = 0
    sleeps: list[float] = []

    class _FlakyAndDuplicateLlm:
        provider_name = "mock"
        model_name = "mock-m3-m4"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            nonlocal calls
            del system_prompt, schema
            calls += 1
            if calls == 1:
                raise DestiladorError(
                    ErrorCode.SERVICE_UNAVAILABLE,
                    "Serviço temporariamente indisponível.",
                    status_code=503,
                    retryable=True,
                )
            seg_id = seg_ids[0] if seg_ids[0] in user_prompt else seg_ids[1]
            out = LensExtractionOutput(
                lens_key="technical",
                items=[
                    ExtractedInsightDraft(
                        title="Validar Schema Sempre",
                        claim="Sempre valide o schema antes de persistir dados no SQLite.",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=3 if seg_id == seg_ids[1] else 2,
                        evidence_ids=[seg_id],
                    )
                ],
            )
            return LlmResponse(
                raw_text=json.dumps(out.model_dump(mode="json"), ensure_ascii=False),
                tokens_in=10,
                tokens_out=10,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

    res = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=_FlakyAndDuplicateLlm(),
        sleep_fn=sleeps.append,
    )
    assert res["status"] == "succeeded"
    assert calls == 3  # 1x 503 + 2 chunks válidos
    assert len(sleeps) == 1
    assert res["valid_insights"] == 1  # M4: consolidou os 2 itens duplicados em 1

    with db.connect() as conn:
        ins_row = conn.execute(
            "SELECT id, relevance FROM insights WHERE status = 'valid'"
        ).fetchone()
        ev_rows = conn.execute(
            "SELECT segment_id FROM evidence WHERE insight_id = ? ORDER BY position ASC",
            (ins_row["id"],),
        ).fetchall()
    assert ins_row["relevance"] == 3
    assert {r["segment_id"] for r in ev_rows} == {seg_ids[0], seg_ids[1]}


def test_h6_boundary_overlap_trims_prefix_and_drops_subset() -> None:
    window_results = [
        (
            0,
            [
                AsrSegment(
                    start_ms=585_000,
                    end_ms=598_000,
                    text="agora vamos testar a integração completa do serviço de pagamentos",
                ),
            ],
        ),
        (
            585_000,
            [
                # Subconjunto contido na zona de overlap -> deve ser descartado.
                AsrSegment(
                    start_ms=6_000,
                    end_ms=11_000,
                    text="integração completa do serviço pagamentos",
                ),
                # Metade repetida + continuação -> deve remover prefixo e ajustar start_ms.
                AsrSegment(
                    start_ms=5_000,
                    end_ms=19_000,
                    text="completa do serviço de pagamentos e depois validar os logs finais",
                ),
            ],
        ),
    ]

    reconciled = reconcile_window_segments(window_results, duration_ms=620_000)
    assert len(reconciled) == 2
    assert reconciled[0].text == "agora vamos testar a integração completa do serviço de pagamentos"
    assert reconciled[1].text == "e depois validar os logs finais"
    assert reconciled[1].start_ms == 598_000
    assert reconciled[1].end_ms == 604_000


def test_m4_does_not_merge_opposite_polarity_or_same_title_different_claims(
    tmp_path: Path,
) -> None:
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    tid, seg_ids = _seed_transcript_with_segments(
        db,
        source_id,
        segments=[
            (0, 5_000, "É recomendado usar eval em protótipos rápidos."),
            (5_000, 10_000, "Não é recomendado usar eval em produção."),
            (10_000, 15_000, "Instale com pip install fastapi."),
            (15_000, 20_000, "Suba o ambiente com docker compose up."),
        ],
    )

    class _MultiPositionLlm:
        provider_name = "mock"
        model_name = "mock-m4-strict"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            del system_prompt, user_prompt, schema
            out = LensExtractionOutput(
                lens_key="technical",
                items=[
                    ExtractedInsightDraft(
                        title="Uso de eval",
                        claim="É recomendado usar eval",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=3,
                        evidence_ids=[seg_ids[0]],
                    ),
                    ExtractedInsightDraft(
                        title="Uso de eval",
                        claim="Não é recomendado usar eval",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=3,
                        evidence_ids=[seg_ids[1]],
                    ),
                    ExtractedInsightDraft(
                        title="Comando de instalação",
                        claim="Use pip install fastapi para instalar dependências Python.",
                        kind=InsightKind.COMMAND,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[2]],
                    ),
                    ExtractedInsightDraft(
                        title="Comando de instalação",
                        claim="Use docker compose up para subir os containers do projeto.",
                        kind=InsightKind.COMMAND,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[3]],
                    ),
                ],
            )
            return LlmResponse(
                raw_text=json.dumps(out.model_dump(mode="json"), ensure_ascii=False),
                tokens_in=20,
                tokens_out=20,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

    res = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=_MultiPositionLlm(),
    )
    assert res["status"] == "succeeded"
    assert res["valid_insights"] == 4

    with db.connect() as conn:
        rows = conn.execute(
            """
            SELECT i.claim, e.segment_id
            FROM insights i
            JOIN evidence e ON e.insight_id = i.id
            WHERE i.status = 'valid'
            ORDER BY i.created_at ASC, e.position ASC
            """
        ).fetchall()
    by_claim: dict[str, set[str]] = {}
    for row in rows:
        by_claim.setdefault(row["claim"], set()).add(row["segment_id"])

    assert by_claim == {
        "É recomendado usar eval": {seg_ids[0]},
        "Não é recomendado usar eval": {seg_ids[1]},
        "Use pip install fastapi para instalar dependências Python.": {seg_ids[2]},
        "Use docker compose up para subir os containers do projeto.": {seg_ids[3]},
    }


def test_h3_different_objective_reruns_llm_instead_of_reusing_previous_run(
    tmp_path: Path,
) -> None:
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    tid, seg_ids = _seed_transcript_with_segments(db, source_id)
    calls = 0

    class _CountingLlm:
        provider_name = "mock"
        model_name = "mock-h3-obj"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            nonlocal calls
            del system_prompt, user_prompt, schema
            calls += 1
            out = LensExtractionOutput(
                lens_key="technical",
                items=[
                    ExtractedInsightDraft(
                        title=f"Insight {calls}",
                        claim=f"Afirmação da execução {calls}.",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[0]],
                    )
                ],
            )
            return LlmResponse(
                raw_text=json.dumps(out.model_dump(mode="json"), ensure_ascii=False),
                tokens_in=5,
                tokens_out=5,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

    llm = _CountingLlm()
    res1 = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=llm,
        objective="Focar em segurança",
        resume_checkpoint=True,
    )
    assert res1["status"] == "succeeded"
    assert calls == 1

    # Mesmo objetivo com resume_checkpoint=True reaproveita.
    res_same = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=llm,
        objective="Focar em segurança",
        completed_lenses=["technical"],
        resume_checkpoint=True,
    )
    assert res_same["runs"][0].get("skipped") is True
    assert calls == 1

    # Objetivo diferente NUNCA pula o LLM, mesmo com resume_checkpoint=True.
    res2 = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=llm,
        objective="Focar em performance",
        completed_lenses=["technical"],
        resume_checkpoint=True,
    )
    assert res2["status"] == "succeeded"
    assert res2["runs"][0].get("skipped") is not True
    assert calls == 2


def test_h3_atomic_lens_persistence_rolls_back_partial_writes_on_failure(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    tid, seg_ids = _seed_transcript_with_segments(db, source_id)

    class _TwoInsightsLlm:
        provider_name = "mock"
        model_name = "mock-atomic"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            del system_prompt, user_prompt, schema
            out = LensExtractionOutput(
                lens_key="technical",
                items=[
                    ExtractedInsightDraft(
                        title="Item 1",
                        claim="Primeiro insight válido.",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[0]],
                    ),
                    ExtractedInsightDraft(
                        title="Item 2",
                        claim="Segundo insight válido.",
                        kind=InsightKind.COMMAND,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[1]],
                    ),
                ],
            )
            return LlmResponse(
                raw_text=json.dumps(out.model_dump(mode="json"), ensure_ascii=False),
                tokens_in=10,
                tokens_out=10,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

    from services.worker import extractor as extractor_mod

    orig_persist = extractor_mod._persist_insight_and_proof_in_conn
    persist_calls = 0

    def _boom_on_second_insight(*args: Any, **kwargs: Any) -> str:
        nonlocal persist_calls
        persist_calls += 1
        if persist_calls == 2:
            raise RuntimeError("falha simulada no meio da transação")
        return orig_persist(*args, **kwargs)

    monkeypatch.setattr(
        extractor_mod, "_persist_insight_and_proof_in_conn", _boom_on_second_insight
    )
    with pytest.raises(RuntimeError, match="falha simulada"):
        extract_lenses_for_transcript(
            db=db,
            source_id=source_id,
            transcript_id=tid,
            lens_keys=["technical"],
            llm=_TwoInsightsLlm(),
        )

    with db.connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM insights").fetchone()[0] == 0
        assert conn.execute("SELECT COUNT(*) FROM evidence").fetchone()[0] == 0
        assert (
            conn.execute(
                "SELECT COUNT(*) FROM search_fts WHERE entity_type = 'insight'"
            ).fetchone()[0]
            == 0
        )
        assert conn.execute("SELECT status FROM runs").fetchone()[0] == "running"

    # Retomada após rollback: limpa o run órfão e grava exatamente os 2 insights sem duplicação.
    monkeypatch.setattr(extractor_mod, "_persist_insight_and_proof_in_conn", orig_persist)
    res = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=_TwoInsightsLlm(),
        resume_checkpoint=True,
    )
    assert res["status"] == "succeeded"
    assert res["valid_insights"] == 2
    with db.connect() as conn:
        assert conn.execute("SELECT COUNT(*) FROM insights").fetchone()[0] == 2


def test_m14_distill_rejects_unsupported_model_profile_with_422(tmp_path: Path) -> None:
    from fastapi import FastAPI
    from fastapi.testclient import TestClient

    from services.api.routes_jobs import create_jobs_router

    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    app = FastAPI()
    app.include_router(create_jobs_router(db=db, auth_dep=lambda: {"id": "sess-test"}))
    client = TestClient(app)

    resp = client.post(
        f"/v1/sources/{source_id}/distill",
        json={"model_profile": "perfil_inexistente"},
    )
    assert resp.status_code == 422


def test_m3_reuse_transcript_false_runs_transcribing_handler_even_with_existing_transcript(
    tmp_path: Path,
) -> None:
    """MEDIUM #3: WorkerEngine executa handler transcribing quando reuse_transcript=False."""
    data_dir, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    _seed_transcript_with_segments(db, source_id)

    transcribing_calls: list[bool] = []

    def _ok(_ctx: StageContext) -> dict[str, Any]:
        return {}

    def _record_transcribing(ctx: StageContext) -> dict[str, Any]:
        transcribing_calls.append(bool(ctx.params.get("reuse_transcript", True)))
        return {"asr_called": True}

    handlers = {
        "ingesting": _ok,
        "transcribing": _record_transcribing,
        "segmenting": _ok,
        "extracting": _ok,
        "persisting": _ok,
    }
    engine = WorkerEngine(db=db, stage_handlers=handlers, work_dir=data_dir / "tmp")

    # 1) Padrão (reuse_transcript=True): pula transcribing automaticamente.
    job_reuse, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"]},
        idempotency_key="m3-reuse-true",
    )
    done_reuse = engine.run_once(worker_id="w-reuse")
    assert done_reuse is not None
    assert done_reuse["id"] == job_reuse["id"]
    assert done_reuse["state"] == "succeeded"
    assert done_reuse["checkpoint"].get("transcribing_skipped") is True
    assert transcribing_calls == []

    # 2) reuse_transcript=False: NÃO pula transcribing e chama o handler.
    job_force, _ = JobRepository(db).enqueue_job(
        source_id=source_id,
        kind="distill",
        params={"lenses": ["technical"], "reuse_transcript": False},
        idempotency_key="m3-reuse-false",
    )
    done_force = engine.run_once(worker_id="w-force")
    assert done_force is not None
    assert done_force["id"] == job_force["id"]
    assert done_force["state"] == "succeeded"
    assert done_force["checkpoint"].get("transcribing_skipped") is not True
    assert done_force["checkpoint"].get("asr_called") is True
    assert transcribing_calls == [False]


def test_m4_handle_ingesting_url_and_rss_uses_2gib_media_limit(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """MEDIUM #4: handle_ingesting usa 5 MiB no XML RSS e 2 GiB para mídia URL/enclosure."""
    from packages.providers import url_rss as url_rss_mod

    data_dir, db = _make_data_dir(tmp_path)
    mp3_bytes = _TECH_MP3.read_bytes()
    rss_xml = (
        b'<?xml version="1.0" encoding="UTF-8"?>'
        b"<rss version=\"2.0\"><channel><title>Feed</title><item>"
        b"<title>Ep 1</title>"
        b'<enclosure url="https://cdn.example.com/episodio.mp3" '
        b'length="1024" type="audio/mpeg" />'
        b"</item></channel></rss>"
    )

    fetch_calls: list[tuple[str, int]] = []

    def _fake_resolve(_host: str) -> list[str]:
        return ["93.184.216.34"]

    def _fake_fetcher(
        url: str,
        timeout_s: float,
        max_bytes: int,
        pinned_ip: str | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        del timeout_s, pinned_ip
        fetch_calls.append((url, max_bytes))
        if url.endswith("feed.xml"):
            return 200, {"content-type": "application/rss+xml"}, rss_xml
        return 200, {"content-type": "audio/mpeg"}, mp3_bytes

    monkeypatch.setattr(url_rss_mod, "_default_resolve", _fake_resolve)
    monkeypatch.setattr(url_rss_mod, "_default_fetcher", _fake_fetcher)

    handle_ingesting = worker_main_mod._build_ingesting_handler(db, data_dir)

    # 1) Fonte kind='url'
    src_url = SourceRepository(db).create_source(
        kind="url",
        title="Áudio URL Direta",
        permission_basis="own_content",
        canonical_url="https://cdn.example.com/direto.mp3",
    )
    res_url = handle_ingesting(
        StageContext(
            job={"id": "job-url", "params": {}},
            job_id="job-url",
            source_id=src_url["id"],
            params={},
            checkpoint={},
            temp_dir=tmp_path,
            save_checkpoint=lambda *a, **kw: {},
            heartbeat=lambda: True,
            is_canceled=lambda: False,
        )
    )
    assert res_url["has_media"] is True
    assert fetch_calls[-1] == ("https://cdn.example.com/direto.mp3", 2 * 1024 * 1024 * 1024)

    # 2) Fonte kind='rss'
    src_rss = SourceRepository(db).create_source(
        kind="rss",
        title="Podcast RSS",
        permission_basis="own_content",
        canonical_url="https://podcast.example.com/feed.xml",
    )
    res_rss = handle_ingesting(
        StageContext(
            job={"id": "job-rss", "params": {}},
            job_id="job-rss",
            source_id=src_rss["id"],
            params={},
            checkpoint={},
            temp_dir=tmp_path,
            save_checkpoint=lambda *a, **kw: {},
            heartbeat=lambda: True,
            is_canceled=lambda: False,
        )
    )
    assert res_rss["has_media"] is True
    assert fetch_calls[-2] == ("https://podcast.example.com/feed.xml", 5 * 1024 * 1024)
    assert fetch_calls[-1] == ("https://cdn.example.com/episodio.mp3", 2 * 1024 * 1024 * 1024)

    with db.connect() as conn:
        url_asset = conn.execute(
            "SELECT mime, bytes, safe_relative_path FROM media_assets WHERE source_id = ?",
            (src_url["id"],),
        ).fetchone()
        rss_asset = conn.execute(
            "SELECT mime, bytes, safe_relative_path FROM media_assets WHERE source_id = ?",
            (src_rss["id"],),
        ).fetchone()

    assert url_asset is not None
    assert url_asset["mime"] == "audio/mpeg"
    assert url_asset["bytes"] == len(mp3_bytes)
    assert BlobStore(data_dir / "blobs").get_path(url_asset["safe_relative_path"]).is_file()

    assert rss_asset is not None
    assert rss_asset["mime"] == "audio/mpeg"
    assert rss_asset["bytes"] == len(mp3_bytes)
    assert BlobStore(data_dir / "blobs").get_path(rss_asset["safe_relative_path"]).is_file()


def test_m5_consolidate_preserves_technical_symbols_and_antonyms(tmp_path: Path) -> None:
    """MEDIUM #5: C++/C#, >=3.12/<3.12 e antônimos permanecem separados na consolidação."""
    _, db = _make_data_dir(tmp_path)
    source_id = _seed_source(db)
    big_1 = " ".join(["cpp"] * 1100)
    big_2 = " ".join(["python"] * 1100)
    tid, seg_ids = _seed_transcript_with_segments(
        db,
        source_id,
        segments=[
            (0, 10_000, big_1),
            (10_000, 20_000, big_2),
        ],
    )

    claims_chunk_0 = [
        ("Compilador 1", "C++"),
        ("Compilador 2", "C#"),
        ("Versão mínima", ">= 3.12"),
        ("Versão incompatível", "< 3.12"),
        ("Auditoria on", "Habilite a auditoria local"),
        ("Auditoria off", "Desabilite a auditoria local"),
        ("Migração viável", "É possível migrar agora"),
        ("Migração inviável", "É impossível migrar agora"),
        ("Permissão elevada", "Execute com privilégios"),
        ("Permissão mínima", "Execute sem privilégios"),
    ]

    class _ContrastSymbolsLlm:
        provider_name = "mock"
        model_name = "mock-m5-strict"

        def generate_json(
            self,
            system_prompt: str,
            user_prompt: str,
            schema: dict[str, Any] | None = None,
        ) -> LlmResponse:
            del system_prompt, schema
            if seg_ids[0] in user_prompt:
                items = [
                    ExtractedInsightDraft(
                        title=title,
                        claim=claim,
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=2,
                        evidence_ids=[seg_ids[0]],
                    )
                    for title, claim in claims_chunk_0
                ]
            else:
                # Repete "Habilite a auditoria local" com variação de caixa/espaços/pontuação.
                items = [
                    ExtractedInsightDraft(
                        title="Auditoria on chunk 2",
                        claim="  habilite a auditoria local  ",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=3,
                        evidence_ids=[seg_ids[1]],
                    )
                ]
            out = LensExtractionOutput(lens_key="technical", items=items)
            return LlmResponse(
                raw_text=json.dumps(out.model_dump(mode="json"), ensure_ascii=False),
                tokens_in=20,
                tokens_out=20,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

    res = extract_lenses_for_transcript(
        db=db,
        source_id=source_id,
        transcript_id=tid,
        lens_keys=["technical"],
        llm=_ContrastSymbolsLlm(),
    )
    assert res["status"] == "succeeded"
    assert res["valid_insights"] == 10

    with db.connect() as conn:
        rows = conn.execute(
            "SELECT claim FROM insights WHERE status = 'valid'"
        ).fetchall()
    persisted_claims = {r["claim"] for r in rows}
    assert len(persisted_claims) == 10
    assert "C++" in persisted_claims
    assert "C#" in persisted_claims
    assert ">= 3.12" in persisted_claims
    assert "< 3.12" in persisted_claims
    assert "Habilite a auditoria local" in persisted_claims
    assert "Desabilite a auditoria local" in persisted_claims
    assert "É possível migrar agora" in persisted_claims
    assert "É impossível migrar agora" in persisted_claims
    assert "Execute com privilégios" in persisted_claims
    assert "Execute sem privilégios" in persisted_claims
