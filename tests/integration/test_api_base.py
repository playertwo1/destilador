"""Testes de integração da API v1 base (F1 / PR-02): AC-14, AC-15, AC-16."""

from __future__ import annotations

import json
import logging
from pathlib import Path

from fastapi.testclient import TestClient

from packages.storage.repositories import SourceRepository
from services.api.app import create_app
from services.api.logging_utils import redact_text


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


def test_post_lenses_rejects_forbidden_prompt_ac14(tmp_path: Path) -> None:
    bootstrap = "boot-secret-lens-ac14"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    for bad_prompt in (
        "Use tool calling para consultar serviços externos.",
        "Execute comando no shell bash.",
        "Faça acesso à rede usando curl https://example.com.",
        "Leia arquivos locais do filesystem.",
    ):
        resp = client.post(
            "/v1/lenses",
            json={
                "key": "malicious-lens",
                "title": "Maliciosa",
                "description": "Tentativa de abuso.",
                "prompt": bad_prompt,
            },
            headers=_auth_header(bootstrap),
        )
        assert resp.status_code == 422
        assert resp.json()["error"]["code"] == "VALIDATION_ERROR"


def test_redact_text_masks_json_and_x_api_key() -> None:
    samples = [
        ('{"token": "tok-json-secret"}', "tok-json-secret"),
        ('{"api_key": "sk-json-secret-123"}', "sk-json-secret-123"),
        ('{"secret": "my super secret"}', "my super secret"),
        ('{"password": "abc\'123zz"}', "123zz"),
        ('{"password": "abc\'123zz"}', "abc'123zz"),
        (r'{\"token\": \"abc123\"}', "abc123"),
        (r"""{\"password\": \"abc'123zz\"}""", "123zz"),
        ('{"secret": "a\\"b\'c"}', "a\\\"b'c"),
        ("x-api-key: hdr-api-key-999", "hdr-api-key-999"),
        ("{'x-api-key': 'hdr-quoted-888'}", "hdr-quoted-888"),
    ]
    for raw, secret in samples:
        redacted = redact_text(raw)
        assert secret not in redacted, f"{secret!r} vazou em {redacted!r}"
        assert "[REDACTED]" in redacted
        assert redact_text(redacted) == redacted


def test_pairing_exchange_rate_limited_after_five_failures_h5(tmp_path: Path) -> None:
    client = _make_client(tmp_path)

    for attempt in range(5):
        resp = client.post(
            "/v1/auth/pairing/exchange",
            json={"code": "000000", "device_name": f"Device-{attempt}"},
        )
        assert resp.status_code == 401
        assert resp.json()["error"]["code"] == "UNAUTHORIZED"

    limited = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": "000000", "device_name": "Device-6"},
    )
    assert limited.status_code == 429
    body = limited.json()
    assert body["error"]["code"] == "RATE_LIMITED"
    assert body["error"]["retryable"] is True


def test_logs_do_not_record_search_query_m16(tmp_path: Path, caplog) -> None:
    bootstrap = "boot-secret-query-log"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    with caplog.at_level(logging.INFO, logger="destilador.api"):
        resp = client.get(
            "/v1/sources?q=segredo_busca",
            headers=_auth_header(bootstrap),
        )
    assert resp.status_code == 200

    logged_text = "\n".join(
        f"{record.getMessage()} {getattr(record, 'path', '')}"
        for record in caplog.records
    )
    assert "segredo_busca" not in logged_text
    assert "?q=" not in logged_text


def test_distill_accepts_contract_section8_fields_m14(tmp_path: Path) -> None:
    bootstrap = "boot-secret-distill"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)
    source = client.app.state.runtime.sources.create_source(
        kind="local_file",
        title="Fonte Distill",
        permission_basis="owned",
        language="pt-BR",
    )

    resp = client.post(
        f"/v1/sources/{source['id']}/distill",
        headers=_auth_header(bootstrap),
        json={
            "lens_ids": ["technical"],
            "model_profile": "local",
            "reuse_transcript": True,
            "objective": "Resumir comandos principais",
        },
    )
    assert resp.status_code == 202
    body = resp.json()
    assert body["state"] == "queued"
    assert body["job_id"]


def test_note_nonexistent_insight_returns_404_l1(tmp_path: Path) -> None:
    bootstrap = "boot-secret-note-l1"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)
    source = client.app.state.runtime.sources.create_source(
        kind="local_file",
        title="Fonte Nota",
        permission_basis="owned",
        language="pt-BR",
    )

    resp = client.post(
        f"/v1/sources/{source['id']}/notes",
        headers=_auth_header(bootstrap),
        json={"note": "Anotação com insight ausente", "insight_id": "insight-inexistente"},
    )
    assert resp.status_code == 404
    assert resp.json()["error"]["code"] == "NOT_FOUND"


def test_non_ascii_bearer_token_returns_401_l2(tmp_path: Path) -> None:
    client = _make_client(tmp_path, bootstrap_token="boot-ascii-secret")
    # Envia header raw UTF-8/latin-1 compatível com ASGI contendo caractere não-ASCII
    resp = client.get(
        "/v1/settings",
        headers=[(b"authorization", "Bearer tokén-não-ascii".encode())],
    )
    assert resp.status_code == 401
    assert resp.json()["error"]["code"] == "UNAUTHORIZED"


def test_duplicate_source_409_includes_request_id_l4(tmp_path: Path) -> None:
    bootstrap = "boot-secret-dup-l4"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)

    mp3_bytes = b"ID3\x04\x00\x00\x00\x00\x00\x00dup-payload-l4"
    first = client.post(
        "/v1/sources/upload",
        headers=_auth_header(bootstrap),
        files={"file": ("a.mp3", mp3_bytes, "audio/mpeg")},
        data={"title": "Original", "permission_confirmed": "true"},
    )
    assert first.status_code == 201

    dup = client.post(
        "/v1/sources/upload",
        headers={**_auth_header(bootstrap), "X-Request-Id": "req_dup_check_1"},
        files={"file": ("b.mp3", mp3_bytes, "audio/mpeg")},
        data={"title": "Duplicado", "permission_confirmed": "true"},
    )
    assert dup.status_code == 409
    assert dup.json()["error"]["code"] == "CONFLICT"
    assert dup.json()["error"]["request_id"] == "req_dup_check_1"
    assert dup.headers.get("X-Request-Id") == "req_dup_check_1"


def test_unauthenticated_upload_rejected_before_reading_body_m8(tmp_path: Path) -> None:
    client = _make_client(tmp_path)
    resp = client.post(
        "/v1/sources/upload",
        files={"file": ("a.mp3", b"ID3" + b"\x00" * 32, "audio/mpeg")},
        data={"title": "Sem Auth", "permission_confirmed": "true"},
    )
    assert resp.status_code == 401
    assert resp.json()["error"]["code"] == "UNAUTHORIZED"
