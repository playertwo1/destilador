"""Aplicação FastAPI mínima do Destilador (F0 / PR-01)."""

from __future__ import annotations

import shutil
import sqlite3
from typing import Any

from fastapi import FastAPI

from packages.domain.version import API_VERSION, APP_VERSION


def _check_sqlite_fts5() -> bool:
    """Verifica se o runtime SQLite suporta FTS5 em memória."""
    conn: sqlite3.Connection | None = None
    try:
        conn = sqlite3.connect(":memory:")
        conn.execute("CREATE VIRTUAL TABLE _fts5_probe USING fts5(content)")
        return True
    except sqlite3.Error:
        return False
    finally:
        if conn is not None:
            conn.close()


def _check_optional_module(module_name: str) -> str:
    """Retorna disponibilidade sem importar pacotes pesados."""
    import importlib.util

    return "available" if importlib.util.find_spec(module_name) is not None else "missing"


def build_health_payload() -> dict[str, Any]:
    """Monta payload público de healthcheck sem segredos."""
    return {
        "status": "ok",
        "version": APP_VERSION,
        "api_version": API_VERSION,
        "components": {
            "api": "ok",
            "sqlite_fts5": "ok" if _check_sqlite_fts5() else "unavailable",
            "ffmpeg": "available" if shutil.which("ffmpeg") else "missing",
            "ffprobe": "available" if shutil.which("ffprobe") else "missing",
            "asr_faster_whisper": _check_optional_module("faster_whisper"),
        },
    }


def create_app() -> FastAPI:
    """Cria a instância FastAPI do Destilador."""
    application = FastAPI(
        title="Destilador API",
        version=APP_VERSION,
        docs_url=f"/{API_VERSION}/docs",
        openapi_url=f"/{API_VERSION}/openapi.json",
    )

    @application.get(f"/{API_VERSION}/health")
    def health() -> dict[str, Any]:
        return build_health_payload()

    return application


app = create_app()
