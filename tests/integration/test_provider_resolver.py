"""Testes de integração para resolução de provedores e gate de consentimento remoto."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.llm import MockLlmAdapter, OllamaLlmAdapter, RemoteLlmAdapter
from packages.providers.provider_resolver import (
    build_llm_adapter_for_profile,
    normalize_model_profile,
    resolve_model_profile,
)
from packages.storage.blobs import BlobStore
from packages.storage.db import Database
from packages.storage.repositories import SettingsRepository
from services.api.app import create_app
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

_TOKEN = "test-provider-resolver-token-123456"


def _headers() -> dict[str, str]:
    return {"Authorization": f"Bearer {_TOKEN}"}


def _make_app(tmp_path: Path) -> tuple[TestClient, Database]:
    data_dir = tmp_path / "data"
    app = create_app(data_dir=data_dir, bootstrap_token=_TOKEN)
    client = TestClient(app)
    db = Database(data_dir / "destilador.db")
    db.migrate()
    return client, db


def _upload_srt(client: TestClient, title: str = "Fonte Teste") -> str:
    srt = "1\n00:00:00,000 --> 00:00:04,000\nValidar schema estrito antes de executar.\n"
    res = client.post(
        "/v1/sources/upload",
        headers=_headers(),
        data={"title": title, "language": "pt-BR", "permission_confirmed": "true"},
        files={"file": ("sample.srt", srt.encode("utf-8"), "application/x-subrip")},
    )
    assert res.status_code == 201
    return str(res.json()["source_id"])


def test_normalize_and_resolve_profile_aliases_and_settings_precedence(tmp_path: Path) -> None:
    db = Database(tmp_path / "test.db")
    db.migrate()
    settings_repo = SettingsRepository(db)

    assert normalize_model_profile("local_ollama") == "ollama"
    assert normalize_model_profile("local") == "ollama"
    assert normalize_model_profile("ollama") == "ollama"
    assert normalize_model_profile("mock") == "mock"
    assert normalize_model_profile("remote_openai") == "remote_openai"
    assert normalize_model_profile("remote_gemini") == "remote_gemini"
    assert normalize_model_profile("local_default") == "local_default"

    with pytest.raises(DestiladorError) as exc_info:
        normalize_model_profile("invalid_profile")
    assert exc_info.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_info.value.status_code == 422

    # Sem provider_profile salvo em app_settings: usa fallback DESTILADOR_LLM_PROVIDER
    resolved_env = resolve_model_profile(
        db, "local_default", env={"DESTILADOR_LLM_PROVIDER": "mock"}
    )
    assert resolved_env.canonical == "mock"

    # Quando app_settings.provider_profile está salvo como 'mock', sobrepõe env=ollama
    settings_repo.patch_settings({"provider_profile": "mock"})
    resolved_saved = resolve_model_profile(
        db, "local_default", env={"DESTILADOR_LLM_PROVIDER": "ollama"}
    )
    assert resolved_saved.canonical == "mock"
    adapter_mock = build_llm_adapter_for_profile(
        db, {"model_profile": "local_default"}, env={"DESTILADOR_LLM_PROVIDER": "ollama"}
    )
    assert isinstance(adapter_mock, MockLlmAdapter)

    # Perfis locais explícitos resolvem para OllamaLlmAdapter mesmo com app_settings='mock'
    for profile in ("local_ollama", "ollama", "local"):
        adapter = build_llm_adapter_for_profile(
            db, {"model_profile": profile}, env={"DESTILADOR_LLM_PROVIDER": "mock"}
        )
        assert isinstance(adapter, OllamaLlmAdapter)
        adapter.close()


def test_api_single_and_batch_distill_reject_remote_without_consent(tmp_path: Path) -> None:
    client, db = _make_app(tmp_path)
    source_id = _upload_srt(client)

    for remote_profile in ("remote_openai", "remote_gemini"):
        res_single = client.post(
            f"/v1/sources/{source_id}/distill",
            headers=_headers(),
            json={"lens_ids": ["technical"], "model_profile": remote_profile},
        )
        assert res_single.status_code == 403
        assert res_single.json()["error"]["code"] == ErrorCode.FORBIDDEN

        res_batch = client.post(
            "/v1/sources/distill/batch",
            headers=_headers(),
            json={
                "source_ids": [source_id],
                "lens_ids": ["technical"],
                "model_profile": remote_profile,
            },
        )
        assert res_batch.status_code == 403
        assert res_batch.json()["error"]["code"] == ErrorCode.FORBIDDEN

    # Aceita local_ollama no contrato da API e grava perfil canônico resolvido
    res_ollama = client.post(
        f"/v1/sources/{source_id}/distill",
        headers=_headers(),
        json={"lens_ids": ["technical"], "model_profile": "local_ollama"},
    )
    assert res_ollama.status_code == 202
    import json

    with db.connect() as conn:
        row = conn.execute(
            "SELECT params_json FROM jobs WHERE id = ?",
            (res_ollama.json()["job_id"],),
        ).fetchone()
    assert row is not None
    assert json.loads(str(row["params_json"]))["model_profile"] == "ollama"

    # Quando remote_enabled=True, API permite enfileirar perfis remotos
    patch_res = client.patch(
        "/v1/settings",
        headers=_headers(),
        json={"remote_enabled": True},
    )
    assert patch_res.status_code == 200

    res_allowed = client.post(
        f"/v1/sources/{source_id}/distill",
        headers=_headers(),
        json={"lens_ids": ["technical"], "model_profile": "remote_openai"},
    )
    assert res_allowed.status_code == 202
    with db.connect() as conn:
        row_remote = conn.execute(
            "SELECT params_json FROM jobs WHERE id = ?",
            (res_allowed.json()["job_id"],),
        ).fetchone()
    assert row_remote is not None
    assert json.loads(str(row_remote["params_json"]))["model_profile"] == "remote_openai"


def test_worker_respects_job_profile_remote_consent_and_toctou_revocation(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Mesmo com DESTILADOR_LLM_PROVIDER=ollama, job com model_profile='mock' roda MockLlmAdapter
    monkeypatch.setenv("DESTILADOR_LLM_PROVIDER", "ollama")
    client, db = _make_app(tmp_path)
    source_id = _upload_srt(client, title="Fonte Mock Override")

    res_mock = client.post(
        f"/v1/sources/{source_id}/distill",
        headers=_headers(),
        json={"lens_ids": ["technical"], "model_profile": "mock"},
    )
    assert res_mock.status_code == 202
    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, tmp_path / "data"))
    done_mock = engine.run_once(worker_id="worker-provider-1")
    assert done_mock is not None
    assert done_mock["state"] == "succeeded"

    # TOCTOU: enfileira remoto com consentimento ativo, revoga antes do worker executar -> FORBIDDEN
    SettingsRepository(db).patch_settings({"remote_enabled": True})
    res_remote = client.post(
        f"/v1/sources/{source_id}/distill",
        headers=_headers(),
        json={"lens_ids": ["technical"], "model_profile": "remote_openai"},
    )
    assert res_remote.status_code == 202
    SettingsRepository(db).patch_settings({"remote_enabled": False})

    done_revoked = engine.run_once(worker_id="worker-provider-2")
    assert done_revoked is not None
    assert done_revoked["state"] == "failed"
    assert done_revoked["error_code"] == ErrorCode.FORBIDDEN

    # Com remote_enabled=True mas sem credencial no ambiente -> falha fechada com FORBIDDEN
    SettingsRepository(db).patch_settings({"remote_enabled": True})
    monkeypatch.delenv("DESTILADOR_OPENAI_API_KEY", raising=False)
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    with pytest.raises(DestiladorError) as exc_missing_key:
        build_llm_adapter_for_profile(db, {"model_profile": "remote_openai"})
    assert exc_missing_key.value.code == ErrorCode.FORBIDDEN
    assert exc_missing_key.value.retryable is False

    # Com remote_enabled=True e credencial configurada -> instancia RemoteLlmAdapter com BudgetGuard
    adapter_openai = build_llm_adapter_for_profile(
        db,
        {"model_profile": "remote_openai"},
        env={
            "DESTILADOR_OPENAI_API_KEY": "test-dummy-openai-credential",
            "DESTILADOR_REMOTE_MAX_COST_USD": "0.75",
        },
    )
    assert isinstance(adapter_openai, RemoteLlmAdapter)
    assert adapter_openai.remote_consent_granted is True
    assert adapter_openai.budget_guard.max_cost_usd == pytest.approx(0.75)
    assert adapter_openai.provider_name == "remote_openai"
    adapter_openai.close()

    adapter_gemini = build_llm_adapter_for_profile(
        db,
        {"model_profile": "remote_gemini"},
        env={
            "DESTILADOR_GEMINI_API_KEY": "test-dummy-gemini-credential",
            "DESTILADOR_REMOTE_MAX_COST_USD": "0.50",
        },
    )
    assert isinstance(adapter_gemini, RemoteLlmAdapter)
    assert adapter_gemini.remote_consent_granted is True
    assert adapter_gemini.budget_guard.max_cost_usd == pytest.approx(0.50)
    assert adapter_gemini.provider_name == "remote_gemini"
    adapter_gemini.close()
    _ = (BlobStore, httpx, Any)
