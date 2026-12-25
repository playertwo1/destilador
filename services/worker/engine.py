"""Motor de execução do worker com retomada por checkpoint, cancelamento e retry."""

from __future__ import annotations

import random
import shutil
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.storage.db import Database
from packages.storage.jobs import PIPELINE_STAGES, JobRepository


@dataclass
class StageContext:
    """Contexto entregue aos handlers de estágio do pipeline."""

    job: dict[str, Any]
    job_id: str
    source_id: str
    params: dict[str, Any]
    checkpoint: dict[str, Any]
    temp_dir: Path
    save_checkpoint: Callable[[str, int, int | None, dict[str, Any] | None], dict[str, Any]]
    heartbeat: Callable[[], bool]
    is_canceled: Callable[[], bool]


StageHandler = Callable[[StageContext], dict[str, Any] | None]


class WorkerEngine:
    """Executa jobs persistidos em fila SQLite com lease, heartbeat e retomada segura."""

    def __init__(
        self,
        db: Database,
        stage_handlers: dict[str, StageHandler] | None = None,
        lease_seconds: int = 30,
        max_retries: int = 2,
        work_dir: Path | None = None,
        sleep_fn: Callable[[float], None] = time.sleep,
    ) -> None:
        self.db = db
        self.jobs = JobRepository(db)
        self.stage_handlers: dict[str, StageHandler] = dict(stage_handlers or {})
        self.lease_seconds = lease_seconds
        self.max_retries = max_retries
        self.work_dir = Path(work_dir) if work_dir else (db.db_path.parent / "tmp" / "jobs")
        self._sleep = sleep_fn

    def job_temp_dir(self, job_id: str) -> Path:
        """Retorna o diretório temporário isolado de um job."""
        return self.work_dir / job_id

    def _cleanup_job_temp_dir(self, job_id: str) -> None:
        target = self.job_temp_dir(job_id)
        if target.exists():
            shutil.rmtree(target, ignore_errors=True)

    def _is_canceled(self, job_id: str) -> bool:
        current = self.jobs.get_job(job_id)
        return current is None or current["state"] == "canceled"

    def _has_valid_transcript(self, source_id: str) -> bool:
        """Verifica se a fonte já possui transcrição válida no SQLite (AC-02)."""
        with self.db.connect() as conn:
            row = conn.execute(
                "SELECT id FROM transcripts WHERE source_id = ? LIMIT 1",
                (source_id,),
            ).fetchone()
            return row is not None

    def _backoff_delay(self, attempt: int) -> float:
        base = min(float(2**attempt), 30.0)
        jitter = 0.5 + random.random() * 0.5
        return base * jitter

    def _execute_stage_with_retry(
        self,
        job_id: str,
        stage: str,
        handler: StageHandler,
        ctx: StageContext,
    ) -> tuple[bool, dict[str, Any] | None, str | None]:
        """Executa um estágio com retry exponencial + jitter apenas para erros transitórios."""
        for attempt in range(self.max_retries + 1):
            if self._is_canceled(job_id) or not self.jobs.heartbeat(job_id, self.lease_seconds):
                return False, None, None
            try:
                result = handler(ctx)
                extra = result if isinstance(result, dict) else None
                return True, extra, None
            except DestiladorError as exc:
                if not exc.retryable or attempt >= self.max_retries:
                    return False, None, exc.code.value
                delay = self._backoff_delay(attempt)
                if self._is_canceled(job_id):
                    return False, None, None
                self._sleep(delay)
            except Exception:
                return False, None, ErrorCode.INTERNAL_ERROR.value
        return False, None, ErrorCode.INTERNAL_ERROR.value

    def run_once(self, worker_id: str = "worker-1") -> dict[str, Any] | None:
        """Adquire e processa um único job elegível da fila."""
        job = self.jobs.acquire_next_job(worker_id=worker_id, lease_seconds=self.lease_seconds)
        if job is None:
            return None

        job_id = job["id"]
        temp_dir = self.job_temp_dir(job_id)
        temp_dir.mkdir(parents=True, exist_ok=True)
        completed: list[str] = list(job.get("completed_stages") or [])
        completed_set = set(completed)
        checkpoint_data: dict[str, Any] = dict(job.get("checkpoint") or {})
        total_stages = len(PIPELINE_STAGES)

        for idx, stage in enumerate(PIPELINE_STAGES):
            if stage in completed_set:
                continue

            if self._is_canceled(job_id) or not self.jobs.heartbeat(job_id, self.lease_seconds):
                self._cleanup_job_temp_dir(job_id)
                return self.jobs.get_job(job_id)

            # AC-02: legenda já presente evita chamada a ASR.
            if stage == "transcribing" and self._has_valid_transcript(job["source_id"]):
                completed_set.add(stage)
                checkpoint_data["asr_called"] = False
                checkpoint_data["transcribing_skipped"] = True
                checkpoint_data["completed_stages"] = [
                    s for s in PIPELINE_STAGES if s in completed_set
                ]
                self.jobs.save_checkpoint(
                    job_id=job_id,
                    stage=stage,
                    work_done=idx + 1,
                    work_total=total_stages,
                    checkpoint_data=checkpoint_data,
                )
                continue

            checkpoint_data["completed_stages"] = [
                s for s in PIPELINE_STAGES if s in completed_set
            ]
            job = self.jobs.save_checkpoint(
                job_id=job_id,
                stage=stage,
                work_done=idx,
                work_total=total_stages,
                checkpoint_data=checkpoint_data,
            )
            if job["state"] == "canceled":
                self._cleanup_job_temp_dir(job_id)
                return job

            handler = self.stage_handlers.get(stage)
            if handler is not None:
                ctx = StageContext(
                    job=job,
                    job_id=job_id,
                    source_id=job["source_id"],
                    params=job["params"],
                    checkpoint=dict(checkpoint_data),
                    temp_dir=temp_dir,
                    save_checkpoint=lambda st, done, total=None, data=None: (
                        self.jobs.save_checkpoint(job_id, st, done, total, data)
                    ),
                    heartbeat=lambda: self.jobs.heartbeat(job_id, self.lease_seconds),
                    is_canceled=lambda: self._is_canceled(job_id),
                )
                ok, extra, error_code = self._execute_stage_with_retry(
                    job_id=job_id,
                    stage=stage,
                    handler=handler,
                    ctx=ctx,
                )
                if not ok:
                    if error_code is not None:
                        self.jobs.complete_job(
                            job_id=job_id,
                            final_state="failed",
                            error_code=error_code,
                        )
                    self._cleanup_job_temp_dir(job_id)
                    return self.jobs.get_job(job_id)
                if extra:
                    checkpoint_data.update(extra)

            if self._is_canceled(job_id) or not self.jobs.heartbeat(job_id, self.lease_seconds):
                self._cleanup_job_temp_dir(job_id)
                return self.jobs.get_job(job_id)

            completed_set.add(stage)
            checkpoint_data["completed_stages"] = [
                s for s in PIPELINE_STAGES if s in completed_set
            ]
            self.jobs.save_checkpoint(
                job_id=job_id,
                stage=stage,
                work_done=idx + 1,
                work_total=total_stages,
                checkpoint_data=checkpoint_data,
            )

        self.jobs.complete_job(job_id=job_id, final_state="succeeded")
        self._cleanup_job_temp_dir(job_id)
        return self.jobs.get_job(job_id)

    def run_forever(
        self,
        worker_id: str = "worker-1",
        poll_interval: float = 0.5,
        stop_event: Any | None = None,
    ) -> None:
        """Executa loop contínuo consumindo jobs da fila até sinal de parada."""
        while True:
            if stop_event is not None and stop_event.is_set():
                return
            processed = self.run_once(worker_id=worker_id)
            if processed is None:
                self._sleep(poll_interval)
