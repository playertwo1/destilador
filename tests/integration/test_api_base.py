"""Testes de integração da API v1 base (F1 / PR-02): AC-14, AC-15, AC-16."""

from __future__ import annotations

import json
import logging
from pathlib import Path

from fastapi.testclient import TestClient

from packages.storage.repositories import SourceRepository
from services.api.app import create_app


def _make_client(tmp_path: Path, bootstrap_token: str = "boot-secret-token-xyz") -> TestClient:
    app = create_app(data_dir=tmp_path / "data", bootstrap_token=bootstrap_token)
    return TestClient(app)


def _auth_header(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def test_health_is_public_and_has_request_id(tmp_path: Path) -> None:
    client = _make_client(tmp_path)
    resp = client.get("/v1/health")
    assert resp.status_code == 200
    assert resp.headers.get("X-Request-Id", "").startswith("req_")
    data = resp.json()
    assert data["status"] == "ok"
    assert "bootstrap" not in json.dumps(data).lower()


def test_auth_rejects_missing_invalid_expired_and_query_token(tmp_path: Path) -> None:
    bootstrap = "boot-secret-token-xyz"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    # Sem token
    r_missing = client.get("/v1/settings")
    assert r_missing.status_code == 401
    body = r_missing.json()
    assert body["error"]["code"] == "UNAUTHORIZED"
    assert body["error"]["request_id"] == r_missing.headers["X-Request-Id"]

    # Token inválido
    r_invalid = client.get("/v1/settings", headers=_auth_header("nao-existe"))
    assert r_invalid.status_code == 401
    assert r_invalid.json()["error"]["code"] == "UNAUTHORIZED"

    # Token em query string (mesmo se válido) é sempre rejeitado com 401
    r_query = client.get(f"/v1/settings?token={bootstrap}")
    assert r_query.status_code == 401
    assert r_query.json()["error"]["code"] == "UNAUTHORIZED"

    # Token em query string com header também rejeitado
    r_query_with_hdr = client.get(
        f"/v1/settings?access_token={bootstrap}",
        headers=_auth_header(bootstrap),
    )
    assert r_query_with_hdr.status_code == 401

    # Sessão expirada é rejeitada com 401
    runtime = client.app.state.runtime
    expired = runtime.sessions.create_session(label="expired-client", ttl_seconds=-10)
    r_expired = client.get("/v1/settings", headers=_auth_header(expired["token"]))
    assert r_expired.status_code == 401
    assert r_expired.json()["error"]["code"] == "UNAUTHORIZED"


def test_pairing_flow_single_use_and_revocation(tmp_path: Path) -> None:
    bootstrap = "boot-secret-token-pairing"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    # Gerar código de pareamento autenticado
    r_code = client.post("/v1/auth/pairing/code", headers=_auth_header(bootstrap))
    assert r_code.status_code == 201
    pairing_code = r_code.json()["code"]
    assert pairing_code

    # Trocar código por sessão (rota pública protegida por código)
    r_exchange = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": pairing_code, "device_name": "Pixel 9"},
    )
    assert r_exchange.status_code == 201
    session = r_exchange.json()
    device_token = session["token"]
    session_id = session["id"]
    assert device_token

    # Usar sessão emitida
    r_settings = client.get("/v1/settings", headers=_auth_header(device_token))
    assert r_settings.status_code == 200

    # Listagem de sessões nunca expõe token
    r_list = client.get("/v1/auth/sessions", headers=_auth_header(device_token))
    assert r_list.status_code == 200
    assert all("token" not in item and "token_hash" not in item for item in r_list.json())

    # Reusar mesmo código falha com 401
    r_reuse = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": pairing_code, "device_name": "Outro Device"},
    )
    assert r_reuse.status_code == 401
    assert r_reuse.json()["error"]["code"] == "UNAUTHORIZED"

    # Revogar sessão e verificar bloqueio imediato
    r_revoke = client.delete(
        f"/v1/auth/sessions/{session_id}",
        headers=_auth_header(bootstrap),
    )
    assert r_revoke.status_code == 200
    assert r_revoke.json() == {"id": session_id, "revoked": True}

    r_after = client.get("/v1/settings", headers=_auth_header(device_token))
    assert r_after.status_code == 401
    assert r_after.json()["error"]["code"] == "UNAUTHORIZED"


def test_settings_reject_secret_keys(tmp_path: Path) -> None:
    bootstrap = "boot-secret-settings"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    for bad_payload in (
        {"api_key": "sk-123"},
        {"openai_token": "tok-abc"},
        {"secret": "my-secret"},
    ):
        resp = client.patch(
            "/v1/settings",
            json=bad_payload,
            headers=_auth_header(bootstrap),
        )
        assert resp.status_code in {400, 422}
        assert "error" in resp.json()

    ok = client.patch(
        "/v1/settings",
        json={"default_language": "en-US", "asr_model": "medium"},
        headers=_auth_header(bootstrap),
    )
    assert ok.status_code == 200
    assert ok.json()["default_language"] == "en-US"
    assert ok.json()["asr_model"] == "medium"


def test_lenses_sources_notes_and_soft_delete(tmp_path: Path) -> None:
    bootstrap = "boot-secret-domain"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    # Lentes seedadas + criação de lente personalizada
    r_lenses = client.get("/v1/lenses", headers=_auth_header(bootstrap))
    assert r_lenses.status_code == 200
    assert len(r_lenses.json()) >= 5

    r_custom = client.post(
        "/v1/lenses",
        json={
            "key": "arquitetura-test",
            "title": "Arquitetura",
            "description": "Decisões arquiteturais.",
            "prompt": "Extraia decisões com evidências.",
        },
        headers=_auth_header(bootstrap),
    )
    assert r_custom.status_code == 201
    assert r_custom.json()["key"] == "arquitetura-test"

    # Cria fonte direto via repositório para testar list/get/notes/soft delete
    runtime = client.app.state.runtime
    repo: SourceRepository = runtime.sources
    created = repo.create_source(
        kind="local_file",
        title="Palestra Teste",
        permission_basis="owned",
        language="pt-BR",
    )
    source_id = created["id"]

    r_list = client.get("/v1/sources", headers=_auth_header(bootstrap))
    assert r_list.status_code == 200
    assert any(item["id"] == source_id for item in r_list.json()["items"])

    r_note = client.post(
        f"/v1/sources/{source_id}/notes",
        json={"note": "Revisar este ponto depois."},
        headers=_auth_header(bootstrap),
    )
    assert r_note.status_code == 201
    note_id = r_note.json()["id"]

    r_notes = client.get(f"/v1/sources/{source_id}/notes", headers=_auth_header(bootstrap))
    assert r_notes.status_code == 200
    assert len(r_notes.json()) == 1

    r_del_note = client.delete(f"/v1/notes/{note_id}", headers=_auth_header(bootstrap))
    assert r_del_note.status_code == 200

    # Soft delete retorna 202 e oculta imediatamente da API
    r_del_src = client.delete(f"/v1/sources/{source_id}", headers=_auth_header(bootstrap))
    assert r_del_src.status_code == 202
    assert r_del_src.json()["id"] == source_id

    r_get_after = client.get(f"/v1/sources/{source_id}", headers=_auth_header(bootstrap))
    assert r_get_after.status_code == 404


def test_backup_and_restore_without_leaking_paths(tmp_path: Path) -> None:
    bootstrap = "boot-secret-backup"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    r_patch = client.patch(
        "/v1/settings",
        json={"asr_model": "large-v3"},
        headers=_auth_header(bootstrap),
    )
    assert r_patch.status_code == 200

    r_backup = client.post("/v1/backups", headers=_auth_header(bootstrap))
    assert r_backup.status_code == 201
    backup = r_backup.json()
    backup_text = json.dumps(backup)
    assert str(tmp_path) not in backup_text
    assert "backup_path" not in backup
    filename = backup["filename"]
    sha256 = backup["db_sha256"]

    # Path traversal rejeitado
    r_trav = client.post(
        "/v1/backups/restore",
        json={"filename": "../destilador.db"},
        headers=_auth_header(bootstrap),
    )
    assert r_trav.status_code == 400

    # Altera setting e restaura backup válido
    client.patch(
        "/v1/settings",
        json={"asr_model": "tiny"},
        headers=_auth_header(bootstrap),
    )
    r_restore = client.post(
        "/v1/backups/restore",
        json={"filename": filename, "expected_sha256": sha256},
        headers=_auth_header(bootstrap),
    )
    assert r_restore.status_code == 200
    assert str(tmp_path) not in json.dumps(r_restore.json())

    r_after = client.get("/v1/settings", headers=_auth_header(bootstrap))
    assert r_after.status_code == 200
    assert r_after.json()["asr_model"] == "large-v3"


def test_logs_redact_bearer_token(tmp_path: Path, caplog) -> None:
    secret_token = "super-sensitive-bearer-token-987654"
    client = _make_client(tmp_path, bootstrap_token=secret_token)

    with caplog.at_level(logging.INFO, logger="destilador.api"):
        client.get("/v1/settings", headers=_auth_header(secret_token))
        client.get(f"/v1/settings?token={secret_token}")

    combined = "\n".join(record.getMessage() for record in caplog.records)
    assert secret_token not in combined


def test_openapi_matches_frozen_doc(tmp_path: Path) -> None:
    client = _make_client(tmp_path)
    resp = client.get("/openapi.json")
    assert resp.status_code == 200
    live = resp.json()

    frozen_path = Path("docs/api/openapi.json")
    assert frozen_path.is_file()
    frozen = json.loads(frozen_path.read_text(encoding="utf-8"))

    assert live["info"]["version"] == frozen["info"]["version"]
    assert set(live["paths"].keys()) == set(frozen["paths"].keys())
    assert live == frozen
