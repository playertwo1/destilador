"""Stub CLI mínimo do worker do Destilador (F0 / PR-01)."""

from __future__ import annotations

import argparse
import json
import sys

from packages.domain.version import API_VERSION, APP_VERSION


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
        description="Worker local do Destilador (stub F0 / PR-01).",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Executa verificação básica e encerra com código 0.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.check:
        return run_check()
    parser.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
