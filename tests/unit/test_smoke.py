"""Testes unitários de smoke do scaffold F0 / PR-01."""

from __future__ import annotations

import importlib
import sqlite3

from fastapi.testclient import TestClient

from packages.domain.version import API_VERSION, APP_VERSION
from services.api.app import app
from services.worker.main import main as worker_main


def test_core_packages_importable() -> None:
    package_names = [
        "packages.domain",
        "packages.providers",
        "packages.storage",
        "services.api",
        "services.worker",
    ]
    for name in package_names:
        module = importlib.import_module(name)
        assert module is not None


def test_health_endpoint() -> None:
    client = TestClient(app)
    response = client.get(f"/{API_VERSION}/health")
    assert response.status_code == 200

    payload = response.json()
    assert payload["status"] == "ok"
    assert payload["version"] == APP_VERSION
    assert payload["api_version"] == API_VERSION
    assert "components" in payload
    assert payload["components"]["api"] == "ok"
    assert payload["components"]["sqlite_fts5"] == "ok"


def test_sqlite_fts5_available() -> None:
    conn = sqlite3.connect(":memory:")
    try:
        conn.execute("CREATE VIRTUAL TABLE docs USING fts5(title, body)")
        conn.execute("INSERT INTO docs (title, body) VALUES (?, ?)", ("Teste", "destilador local"))
        row = conn.execute(
            "SELECT title FROM docs WHERE docs MATCH ?", ("destilador",)
        ).fetchone()
        assert row == ("Teste",)
    finally:
        conn.close()


def test_worker_check_cli() -> None:
    exit_code = worker_main(["--check"])
    assert exit_code == 0
