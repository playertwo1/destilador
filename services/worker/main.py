"""CLI do worker local do Destilador (F1 / PR-03)."""

from __future__ import annotations

import argparse
import json
import sys
import threading
from pathlib import Path

from packages.domain.version import API_VERSION, APP_VERSION
from packages.storage.db import Database
from services.worker.engine import WorkerEngine


def run_check() -> int:
    """Executa verificação básica do ambiente do worker sem iniciar loop."""
    payload = {
        "worker": "ok",
        "version": APP_VERSION,
        "api_version": API_VERSION,
    }
    print(json.dumps(payload, ensure_ascii=False))
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="destilador-worker",
        description="Worker local do Destilador (fila SQLite com lease e checkpoint).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Executa verificação básica e encerra com código 0.",
    )
    parser.add_argument(
        "--once",
        action="store_true",
        help="Processa no máximo um job elegível da fila e encerra.",
    )
    parser.add_argument(
        "--data-dir",
        type=Path,
        default=Path("data"),
        help="Diretório de dados contendo o banco SQLite (destilador.db).",
    )
    parser.add_argument(
        "--worker-id",
        type=str,
        default="worker-1",
        help="Identificador lógico deste worker.",
    )
    parser.add_argument(
        "--lease-seconds",
        type=int,
        default=30,
        help="Duração do lease em segundos.",
    )
    parser.add_argument(
        "--poll-interval",
        type=float,
        default=0.5,
        help="Intervalo de polling em segundos no loop contínuo.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.check:
        return run_check()

    db_path = Path(args.data_dir) / "destilador.db"
    db = Database(db_path)
    db.migrate()
    engine = WorkerEngine(db=db, lease_seconds=args.lease_seconds)

    if args.once:
        job = engine.run_once(worker_id=args.worker_id)
        payload = {
            "processed": job is not None,
            "job_id": job["id"] if job else None,
            "state": job["state"] if job else None,
        }
        print(json.dumps(payload, ensure_ascii=False))
        return 0

    stop_event = threading.Event()
    try:
        engine.run_forever(
            worker_id=args.worker_id,
            poll_interval=args.poll_interval,
            stop_event=stop_event,
        )
    except KeyboardInterrupt:
        stop_event.set()
    return 0


if __name__ == "__main__":
    sys.exit(main())
