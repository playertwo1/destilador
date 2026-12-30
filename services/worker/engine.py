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
from packages.storage.jobs import PIPELINE_STAGES, TERMINAL_STATES, JobRepository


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
    worker_id: str = "worker-1"


StageHandler = Callable[[StageContext], dict[str, Any] | None]


class WorkerEngine:
    """Executa jobs persistidos em fila SQLite com lease, heartbeat e retomada segura."""

    def __init__(
        self,
        db: Database,
        stage_handlers: dict[str, StageHandler] | None = None,
        lease_seconds: int = 30,
        max_retries: int = 2,
        max_attempts: int = 3,
        work_dir: Path | None = None,
        sleep_fn: Callable[[float], None] = time.sleep,
    ) -> None:
        self.db = db
        self.jobs = JobRepository(db)
        self.stage_handlers: dict[str, StageHandler] = dict(stage_handlers or {})
        self.lease_seconds = lease_seconds
        self.max_retries = max_retries
        self.max_attempts = max_attempts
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
        current = self.jobs.get_job_status(job_id)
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
        worker_id: str,
    ) -> tuple[bool, dict[str, Any] | None, str | None]:
        """Executa um estágio com retry exponencial + jitter apenas para erros transitórios."""
        for attempt in range(self.max_retries + 1):
            if self._is_canceled(job_id) or not self.jobs.heartbeat(
                job_id, self.lease_seconds, worker_id=worker_id
            ):
                return False, None, None
            try:
                result = handler(ctx)
                extra = result if isinstance(result, dict) else None
                return True, extra, None
            except DestiladorError as exc:
                if not exc.retryable or attempt >= self.max_retries:
                    error_extra: dict[str, Any] = {"error_message": exc.message}
                    if exc.alternatives:
                        error_extra["alternatives"] = list(exc.alternatives)
                    return False, error_extra, exc.code.value
                delay = self._backoff_delay(attempt)
                if self._is_canceled(job_id):
                    return False, None, None
                self._sleep(delay)
            except Exception:
                return False, None, ErrorCode.INTERNAL_ERROR.value
        return False, None, ErrorCode.INTERNAL_ERROR.value

    def run_once(self, worker_id: str = "worker-1") -> dict[str, Any] | None:
        """Adquire e processa um único job elegível da fila."""
        job = self.jobs.acquire_next_job(
            worker_id=worker_id,
            lease_seconds=self.lease_seconds,
            max_attempts=self.max_attempts,
        )
        if job is None:
            return None

        job_id = job["id"]
        temp_dir = self.job_temp_dir(job_id)
        temp_dir.mkdir(parents=True, exist_ok=True)
        completed: list[str] = list(job.get("completed_stages") or [])
        completed_set = set(completed)
        checkpoint_data: dict[str, Any] = dict(job.get("checkpoint") or {})
        final_state = "partial" if checkpoint_data.get("final_state") == "partial" else "succeeded"
        total_stages = len(PIPELINE_STAGES)

        def _ctx_save_checkpoint(
            st: str,
            done: int,
            total: int | None = None,
            data: dict[str, Any] | None = None,
        ) -> dict[str, Any]:
            if data:
                checkpoint_data.update(data)
            return self.jobs.save_checkpoint(
                job_id=job_id,
                stage=st,
                work_done=done,
                work_total=total,
                checkpoint_data=data,
                worker_id=worker_id,
            )

        for idx, stage in enumerate(PIPELINE_STAGES):
            if stage in completed_set:
                continue

            if self._is_canceled(job_id) or not self.jobs.heartbeat(
                job_id, self.lease_seconds, worker_id=worker_id
            ):
                self._cleanup_job_temp_dir(job_id)
                return self.jobs.get_job(job_id)

            # AC-02: legenda já presente evita chamada a ASR quando reuse_transcript=True.
            reuse_transcript = bool((job.get("params") or {}).get("reuse_transcript", True))
            if (
                stage == "transcribing"
                and reuse_transcript is True
                and self._has_valid_transcript(job["source_id"])
            ):
                completed_set.add(stage)
                checkpoint_data["asr_called"] = False
                checkpoint_data["transcribing_skipped"] = True
                checkpoint_data["completed_stages"] = [
                    s for s in PIPELINE_STAGES if s in completed_set
                ]
                saved = self.jobs.save_checkpoint(
                    job_id=job_id,
                    stage=stage,
                    work_done=idx + 1,
                    work_total=total_stages,
                    checkpoint_data=checkpoint_data,
                    worker_id=worker_id,
                )
                if saved["state"] in TERMINAL_STATES or (
                    saved.get("lease_owner") and saved.get("lease_owner") != worker_id
                ):
                    self._cleanup_job_temp_dir(job_id)
                    return saved
                continue

            checkpoint_data["completed_stages"] = [s for s in PIPELINE_STAGES if s in completed_set]
            job = self.jobs.save_checkpoint(
                job_id=job_id,
                stage=stage,
                work_done=idx,
                work_total=total_stages,
                checkpoint_data=checkpoint_data,
                worker_id=worker_id,
            )
            if job["state"] in TERMINAL_STATES or (
                job.get("lease_owner") and job.get("lease_owner") != worker_id
            ):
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
                    save_checkpoint=_ctx_save_checkpoint,
                    heartbeat=lambda: self.jobs.heartbeat(
                        job_id, self.lease_seconds, worker_id=worker_id
                    ),
                    is_canceled=lambda: self._is_canceled(job_id),
                    worker_id=worker_id,
                )
                ok, extra, error_code = self._execute_stage_with_retry(
                    job_id=job_id,
                    stage=stage,
                    handler=handler,
                    ctx=ctx,
                    worker_id=worker_id,
                )
                if not ok:
                    if extra:
                        checkpoint_data.update(extra)
                        self.jobs.save_checkpoint(
                            job_id=job_id,
                            stage=stage,
                            work_done=idx,
                            work_total=total_stages,
                            checkpoint_data=checkpoint_data,
                            worker_id=worker_id,
                        )
                    if error_code is not None:
                        self.jobs.complete_job(
                            job_id=job_id,
                            final_state="failed",
                            error_code=error_code,
                            worker_id=worker_id,
                        )
                    self._cleanup_job_temp_dir(job_id)
                    return self.jobs.get_job(job_id)
                if extra:
                    checkpoint_data.update(extra)
                    if extra.get("final_state") == "partial" or extra.get("status") == "partial":
                        final_state = "partial"
                        checkpoint_data["final_state"] = "partial"

            if self._is_canceled(job_id) or not self.jobs.heartbeat(
                job_id, self.lease_seconds, worker_id=worker_id
            ):
                self._cleanup_job_temp_dir(job_id)
                return self.jobs.get_job(job_id)

            completed_set.add(stage)
            checkpoint_data["completed_stages"] = [s for s in PIPELINE_STAGES if s in completed_set]
            self.jobs.save_checkpoint(
                job_id=job_id,
                stage=stage,
                work_done=idx + 1,
                work_total=total_stages,
                checkpoint_data=checkpoint_data,
                worker_id=worker_id,
            )

        self.jobs.complete_job(job_id=job_id, final_state=final_state, worker_id=worker_id)
        self._cleanup_job_temp_dir(job_id)
        return self.jobs.get_job(job_id)

    def run_forever(
        self,
        worker_id: str = "worker-1",
        poll_interval: float = 0.5,
        max_poll_interval: float = 5.0,
        stop_event: Any | None = None,
    ) -> None:
        """Executa loop contínuo consumindo jobs da fila com backoff ocioso limitado."""
        base_delay = max(0.0, float(poll_interval))
        cap_delay = max(base_delay, float(max_poll_interval))
        current_delay = base_delay
        while True:
            if stop_event is not None and stop_event.is_set():
                return
            processed = self.run_once(worker_id=worker_id)
            if processed is None:
                self._sleep(current_delay)
                if base_delay > 0:
                    current_delay = min(current_delay * 2.0, cap_delay)
            else:
                current_delay = base_delay
