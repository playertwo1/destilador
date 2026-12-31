"""Hub compartilhado em processo para multiplexar eventos SSE de jobs via SQLite WAL."""

from __future__ import annotations

import asyncio
import contextlib
import sqlite3
from typing import Any

from packages.storage.db import Database
from packages.storage.jobs import TERMINAL_STATES, JobRepository

JobSignature = tuple[Any, Any, Any, Any]


def job_status_signature(job: dict[str, Any]) -> JobSignature:
    """Assinatura usada para detectar mudanças reais de progresso ou estado do job."""
    return (
        job["state"],
        job["stage"],
        job["work_done"],
        job["updated_at"],
    )


class JobEventHub:
    """Multiplexa atualizações de jobs observados sobre uma única conexão SQLite somente leitura.

    Um único observador em background verifica ``PRAGMA data_version`` na conexão
    somente leitura reutilizada e consulta apenas os ``job_id``s ativos quando o
    banco muda (ou quando novos jobs entram em observação). Quando o último
    assinante desconecta, o observador é cancelado e a conexão é fechada.
    """

    def __init__(
        self,
        db: Database,
        *,
        poll_interval: float = 0.25,
        keepalive_interval: float = 15.0,
        disconnect_check_interval: float = 0.5,
        subscriber_queue_size: int = 32,
    ) -> None:
        self.db = db
        self._repo = JobRepository(db)
        self.poll_interval = max(0.005, float(poll_interval))
        self.keepalive_interval = max(0.01, float(keepalive_interval))
        self.disconnect_check_interval = max(0.01, float(disconnect_check_interval))
        self._subscriber_queue_size = max(1, int(subscriber_queue_size))

        self._subscribers: dict[str, set[asyncio.Queue[dict[str, Any] | None]]] = {}
        self._last_signatures: dict[str, JobSignature] = {}
        self._last_snapshots: dict[str, dict[str, Any]] = {}
        self._pending_refresh: set[str] = set()
        self._watcher_task: asyncio.Task[None] | None = None

    @property
    def is_watching(self) -> bool:
        """Indica se o observador compartilhado está ativo."""
        return self._watcher_task is not None and not self._watcher_task.done()

    @property
    def subscriber_count(self) -> int:
        """Quantidade total de assinantes SSE conectados ao hub."""
        return sum(len(queues) for queues in self._subscribers.values())

    @property
    def watched_job_ids(self) -> frozenset[str]:
        """Conjunto de ``job_id``s atualmente com pelo menos um assinante."""
        return frozenset(self._subscribers.keys())

    def subscribe(
        self,
        job_id: str,
        *,
        initial_signature: JobSignature | None = None,
    ) -> asyncio.Queue[dict[str, Any] | None]:
        """Registra um assinante para ``job_id`` e inicia o observador se necessário."""
        queue: asyncio.Queue[dict[str, Any] | None] = asyncio.Queue(
            maxsize=self._subscriber_queue_size
        )
        subscribers = self._subscribers.setdefault(job_id, set())
        is_new_job = len(subscribers) == 0
        subscribers.add(queue)

        if is_new_job:
            if initial_signature is not None:
                self._last_signatures[job_id] = initial_signature
            self._pending_refresh.add(job_id)
        else:
            cached = self._last_snapshots.get(job_id)
            if cached is not None and (
                initial_signature is None or job_status_signature(cached) != initial_signature
            ):
                self._enqueue(queue, cached)
            else:
                self._pending_refresh.add(job_id)

        self._ensure_watcher_started()
        return queue

    def unsubscribe(
        self,
        job_id: str,
        queue: asyncio.Queue[dict[str, Any] | None],
    ) -> None:
        """Remove o assinante e encerra o observador quando o último cliente sai."""
        subscribers = self._subscribers.get(job_id)
        if subscribers is not None:
            subscribers.discard(queue)
            if not subscribers:
                self._subscribers.pop(job_id, None)
                self._last_signatures.pop(job_id, None)
                self._last_snapshots.pop(job_id, None)
                self._pending_refresh.discard(job_id)

        if not self._subscribers and self._watcher_task is not None:
            task = self._watcher_task
            self._watcher_task = None
            if not task.done():
                task.cancel()

    async def aclose(self) -> None:
        """Encerra todos os assinantes e aguarda a parada limpa do observador."""
        for job_id, subscribers in list(self._subscribers.items()):
            for queue in list(subscribers):
                self._enqueue(queue, None)
            self._subscribers.pop(job_id, None)
        self._last_signatures.clear()
        self._last_snapshots.clear()
        self._pending_refresh.clear()

        task = self._watcher_task
        self._watcher_task = None
        if task is not None:
            if not task.done():
                task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task

    def _ensure_watcher_started(self) -> None:
        if self._watcher_task is None or self._watcher_task.done():
            self._watcher_task = asyncio.create_task(
                self._watcher_loop(),
                name="destilador-job-event-hub-watcher",
            )

    def _enqueue(
        self,
        queue: asyncio.Queue[dict[str, Any] | None],
        item: dict[str, Any] | None,
    ) -> None:
        if queue.full():
            with contextlib.suppress(asyncio.QueueEmpty):
                queue.get_nowait()
        with contextlib.suppress(asyncio.QueueFull):
            queue.put_nowait(item)

    def _dispatch(self, job_id: str, item: dict[str, Any] | None) -> None:
        subscribers = self._subscribers.get(job_id)
        if not subscribers:
            return
        for queue in list(subscribers):
            self._enqueue(queue, item)

    def _poll_watched_jobs(
        self,
        conn: sqlite3.Connection,
        watched_ids: list[str],
        pending_ids: list[str],
        last_data_version: int | None,
    ) -> tuple[int | None, dict[str, dict[str, Any]], list[str]]:
        row = conn.execute("PRAGMA data_version").fetchone()
        current_version = int(row[0]) if row is not None else None

        if last_data_version is not None and current_version == last_data_version:
            watched_set = set(watched_ids)
            ids_to_query = [jid for jid in pending_ids if jid in watched_set]
        else:
            ids_to_query = watched_ids

        if not ids_to_query:
            return current_version, {}, []

        found = self._repo.get_job_statuses_by_ids(conn, ids_to_query)
        missing = [jid for jid in ids_to_query if jid not in found]
        return current_version, found, missing

    async def _watcher_loop(self) -> None:
        conn: sqlite3.Connection | None = None
        last_data_version: int | None = None
        current_task = asyncio.current_task()
        try:
            conn = await asyncio.to_thread(self.db.open_readonly_connection)
            while self._subscribers:
                watched_ids = list(self._subscribers.keys())
                pending_ids = list(self._pending_refresh)
                self._pending_refresh.clear()

                last_data_version, found, missing = await asyncio.to_thread(
                    self._poll_watched_jobs,
                    conn,
                    watched_ids,
                    pending_ids,
                    last_data_version,
                )

                for job_id, job in found.items():
                    if job_id not in self._subscribers:
                        continue
                    sig = job_status_signature(job)
                    previous_sig = self._last_signatures.get(job_id)
                    self._last_snapshots[job_id] = job
                    if previous_sig != sig:
                        self._last_signatures[job_id] = sig
                        self._dispatch(job_id, job)
                    elif job["state"] in TERMINAL_STATES:
                        self._dispatch(job_id, job)

                for missing_id in missing:
                    if missing_id not in self._subscribers:
                        continue
                    self._last_signatures.pop(missing_id, None)
                    self._last_snapshots.pop(missing_id, None)
                    self._dispatch(missing_id, None)

                if not self._subscribers:
                    break
                await asyncio.sleep(self.poll_interval)
        except asyncio.CancelledError:
            raise
        finally:
            if conn is not None:
                with contextlib.suppress(Exception):
                    conn.close()
            if self._watcher_task is current_task:
                self._watcher_task = None
