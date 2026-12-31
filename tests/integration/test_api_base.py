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
        (r"{\"token\": \"abc123\"}", "abc123"),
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
        f"{record.getMessage()} {getattr(record, 'path', '')}" for record in caplog.records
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


def test_list_and_get_sources_return_real_status_insights_count_and_progress_h1(
    tmp_path: Path,
) -> None:
    bootstrap = "boot-secret-sources-h1"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)
    runtime = client.app.state.runtime

    src_no_job = runtime.sources.create_source(
        kind="local_file",
        title="Sem Job",
        permission_basis="owned",
        language="pt-BR",
    )
    src_active = runtime.sources.create_source(
        kind="local_file",
        title="Em Transcricao",
        permission_basis="owned",
        language="pt-BR",
    )
    src_partial = runtime.sources.create_source(
        kind="local_file",
        title="Parcial",
        permission_basis="owned",
        language="pt-BR",
    )
    src_succeeded = runtime.sources.create_source(
        kind="local_file",
        title="Concluida",
        permission_basis="owned",
        language="en-US",
    )

    lenses = runtime.lenses.list_lenses()
    tech_lens = next(item for item in lenses if item["key"] == "technical")

    with runtime.db.connect() as conn:
        # Active job: transcribing with 3/8 -> progress 0.375
        conn.execute(
            """
            INSERT INTO jobs (
                id, source_id, kind, params_json, state, stage,
                work_done, work_total, attempts, created_at, updated_at
            ) VALUES (?, ?, 'distill', '{}', 'transcribing', 'transcribe', 3, 8, 1,
                      '2026-01-01T00:01:00Z', '2026-01-01T00:01:00Z')
            """,
            ("job-active", src_active["id"]),
        )
        # Partial job: latest state is partial -> progress None
        conn.execute(
            """
            INSERT INTO jobs (
                id, source_id, kind, params_json, state, stage,
                work_done, work_total, attempts, created_at, updated_at
            ) VALUES (?, ?, 'distill', '{}', 'partial', 'extract', 2, 5, 1,
                      '2026-01-01T00:02:00Z', '2026-01-01T00:02:00Z')
            """,
            ("job-partial", src_partial["id"]),
        )
        # Succeeded job after an older failed job -> status must be "ready"
        conn.execute(
            """
            INSERT INTO jobs (
                id, source_id, kind, params_json, state, stage,
                work_done, work_total, attempts, created_at, updated_at
            ) VALUES (?, ?, 'distill', '{}', 'failed', 'extract', 0, 5, 1,
                      '2026-01-01T00:01:00Z', '2026-01-01T00:01:00Z')
            """,
            ("job-old-fail", src_succeeded["id"]),
        )
        conn.execute(
            """
            INSERT INTO jobs (
                id, source_id, kind, params_json, state, stage,
                work_done, work_total, attempts, created_at, updated_at
            ) VALUES (?, ?, 'distill', '{}', 'succeeded', 'index', 5, 5, 1,
                      '2026-01-01T00:03:00Z', '2026-01-01T00:03:00Z')
            """,
            ("job-new-ok", src_succeeded["id"]),
        )

        # Transcript + run + 2 valid insights + 1 rejected insight on src_partial
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, language, content_hash, created_at
            ) VALUES (?, ?, 'asr', 'pt-BR', 'hash-h1', '2026-01-01T00:00:00Z')
            """,
            ("tr-h1", src_partial["id"]),
        )
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version,
                provider, model, prompt_hash, status, created_at
            ) VALUES (?, ?, ?, ?, 1, 'local', 'llama', 'ph-1', 'succeeded', '2026-01-01T00:02:00Z')
            """,
            ("run-h1", src_partial["id"], "tr-h1", tech_lens["id"]),
        )
        conn.execute(
            """
            INSERT INTO insights (
                id, run_id, title, claim, kind, support_kind, relevance, status, created_at
            ) VALUES
                ('ins-1', 'run-h1', 'I1', 'Claim 1', 'concept', 'direct', 3, 'valid',
                 '2026-01-01T00:02:01Z'),
                ('ins-2', 'run-h1', 'I2', 'Claim 2', 'concept', 'direct', 2, 'valid',
                 '2026-01-01T00:02:02Z'),
                ('ins-3', 'run-h1', 'I3', 'Claim 3', 'concept', 'direct', 1, 'rejected',
                 '2026-01-01T00:02:03Z')
            """
        )

    list_resp = client.get("/v1/sources", headers=_auth_header(bootstrap))
    assert list_resp.status_code == 200
    by_id = {item["id"]: item for item in list_resp.json()["items"]}

    assert by_id[src_no_job["id"]]["status"] == "ready"
    assert by_id[src_no_job["id"]]["insights_count"] == 0
    assert by_id[src_no_job["id"]]["progress"] is None

    assert by_id[src_active["id"]]["status"] == "transcribing"
    assert by_id[src_active["id"]]["progress"] == 0.375
    assert by_id[src_active["id"]]["insights_count"] == 0

    assert by_id[src_partial["id"]]["status"] == "partial"
    assert by_id[src_partial["id"]]["progress"] is None
    assert by_id[src_partial["id"]]["insights_count"] == 2

    assert by_id[src_succeeded["id"]]["status"] == "ready"
    assert by_id[src_succeeded["id"]]["progress"] is None

    # GET /v1/sources/{id} deve refletir os mesmos campos calculados
    detail_resp = client.get(
        f"/v1/sources/{src_partial['id']}",
        headers=_auth_header(bootstrap),
    )
    assert detail_resp.status_code == 200
    detail = detail_resp.json()
    assert detail["status"] == "partial"
    assert detail["insights_count"] == 2
    assert detail["progress"] is None


def test_list_sources_filters_language_status_and_lens_h2(tmp_path: Path) -> None:
    bootstrap = "boot-secret-sources-h2"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)
    runtime = client.app.state.runtime

    src_pt_ready = runtime.sources.create_source(
        kind="local_file",
        title="PT Ready",
        permission_basis="owned",
        language="pt-BR",
    )
    src_pt_proc = runtime.sources.create_source(
        kind="local_file",
        title="PT Processing",
        permission_basis="owned",
        language="pt",
    )
    src_en_partial = runtime.sources.create_source(
        kind="local_file",
        title="EN Partial",
        permission_basis="owned",
        language="en-US",
    )

    lenses = runtime.lenses.list_lenses()
    tech_lens = next(item for item in lenses if item["key"] == "technical")
    practical_lens = next(item for item in lenses if item["key"] == "practical")

    with runtime.db.connect() as conn:
        conn.execute(
            """
            INSERT INTO jobs (
                id, source_id, kind, params_json, state, stage,
                work_done, work_total, attempts, created_at, updated_at
            ) VALUES
                ('j-proc', ?, 'distill', '{}', 'extracting', 'extract', 1, 4, 1,
                 '2026-01-01T00:01:00Z', '2026-01-01T00:01:00Z'),
                ('j-part', ?, 'distill', '{}', 'partial', 'extract', 1, 2, 1,
                 '2026-01-01T00:01:00Z', '2026-01-01T00:01:00Z')
            """,
            (src_pt_proc["id"], src_en_partial["id"]),
        )
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, language, content_hash, created_at
            ) VALUES
                ('tr-1', ?, 'asr', 'pt-BR', 'h1', '2026-01-01T00:00:00Z'),
                ('tr-2', ?, 'asr', 'en-US', 'h2', '2026-01-01T00:00:00Z')
            """,
            (src_pt_ready["id"], src_en_partial["id"]),
        )
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version,
                provider, model, prompt_hash, status, created_at
            ) VALUES
                ('r-tech', ?, 'tr-1', ?, 1, 'local', 'llama', 'ph-1', 'succeeded',
                 '2026-01-01T00:01:00Z'),
                ('r-prac', ?, 'tr-2', ?, 1, 'local', 'llama', 'ph-2', 'succeeded',
                 '2026-01-01T00:01:00Z')
            """,
            (
                src_pt_ready["id"],
                tech_lens["id"],
                src_en_partial["id"],
                practical_lens["id"],
            ),
        )

    # language=pt casa com pt-BR e pt (case-insensitive)
    r_pt = client.get("/v1/sources?language=pt", headers=_auth_header(bootstrap))
    assert r_pt.status_code == 200
    assert {item["id"] for item in r_pt.json()["items"]} == {
        src_pt_ready["id"],
        src_pt_proc["id"],
    }

    # status=processing casa com último job ativo
    r_proc = client.get("/v1/sources?status=processing", headers=_auth_header(bootstrap))
    assert r_proc.status_code == 200
    assert [item["id"] for item in r_proc.json()["items"]] == [src_pt_proc["id"]]

    # status=ready casa com fonte sem job (ou succeeded)
    r_ready = client.get("/v1/sources?status=ready", headers=_auth_header(bootstrap))
    assert r_ready.status_code == 200
    assert [item["id"] for item in r_ready.json()["items"]] == [src_pt_ready["id"]]

    # status=partial casa com último job partial
    r_partial = client.get("/v1/sources?status=partial", headers=_auth_header(bootstrap))
    assert r_partial.status_code == 200
    assert [item["id"] for item in r_partial.json()["items"]] == [src_en_partial["id"]]

    # lens=technical filtra apenas fontes com run dessa lente (por key ou id)
    r_lens_key = client.get("/v1/sources?lens=technical", headers=_auth_header(bootstrap))
    assert r_lens_key.status_code == 200
    assert [item["id"] for item in r_lens_key.json()["items"]] == [src_pt_ready["id"]]

    r_lens_id = client.get(
        f"/v1/sources?lens={tech_lens['id']}",
        headers=_auth_header(bootstrap),
    )
    assert r_lens_id.status_code == 200
    assert [item["id"] for item in r_lens_id.json()["items"]] == [src_pt_ready["id"]]


def test_custom_lens_update_and_delete_lifecycle(tmp_path: Path) -> None:
    bootstrap = "boot-secret-custom-lens-crud"
    client = _make_client(tmp_path, bootstrap_token=bootstrap)
    runtime = client.app.state.runtime
    headers = _auth_header(bootstrap)

    # Native lenses have is_custom=False and reject update/delete with 409
    lenses_before = client.get("/v1/lenses", headers=headers)
    assert lenses_before.status_code == 200
    native_lens = next(item for item in lenses_before.json() if item["key"] == "technical")
    assert native_lens["is_custom"] is False

    native_patch = client.patch(
        f"/v1/lenses/{native_lens['id']}",
        headers=headers,
        json={
            "title": "Tentativa Nativa",
            "description": "Desc",
            "prompt": "Extraia pontos objetivos com citacoes.",
        },
    )
    assert native_patch.status_code == 409
    assert native_patch.json()["error"]["code"] == "CONFLICT"

    native_delete = client.delete(
        f"/v1/lenses/{native_lens['id']}",
        headers=headers,
    )
    assert native_delete.status_code == 409
    assert native_delete.json()["error"]["code"] == "CONFLICT"

    # Create a custom lens
    created = client.post(
        "/v1/lenses",
        headers=headers,
        json={
            "key": "audit_notes",
            "title": "Notas de Auditoria",
            "description": "Resumo inicial",
            "prompt": "Extraia decisões e riscos objetivos em tópicos curtos.",
        },
    )
    assert created.status_code == 201
    lens_v1 = created.json()
    assert lens_v1["is_custom"] is True
    assert lens_v1["version"] == 1

    # Prompt validation on PATCH rejects forbidden tool-use instructions with 422
    bad_patch = client.patch(
        f"/v1/lenses/{lens_v1['id']}",
        headers=headers,
        json={
            "title": "Notas de Auditoria",
            "description": "Resumo inicial",
            "prompt": "Execute curl https://example.com e leia arquivos locais.",
        },
    )
    assert bad_patch.status_code == 422

    # Unreferenced custom lens updates in-place (same id and version)
    patched_in_place = client.patch(
        f"/v1/lenses/{lens_v1['id']}",
        headers=headers,
        json={
            "title": "Notas de Auditoria v1b",
            "description": "Descrição atualizada",
            "prompt": "Liste riscos, responsáveis e prazos com citações.",
        },
    )
    assert patched_in_place.status_code == 200
    body_v1b = patched_in_place.json()
    assert body_v1b["id"] == lens_v1["id"]
    assert body_v1b["version"] == 1
    assert body_v1b["title"] == "Notas de Auditoria v1b"
    assert body_v1b["is_custom"] is True

    # Unreferenced custom lens hard-deletes
    deleted_unreferenced = client.delete(f"/v1/lenses/{lens_v1['id']}", headers=headers)
    assert deleted_unreferenced.status_code == 200
    assert deleted_unreferenced.json() == {
        "id": lens_v1["id"],
        "deleted": True,
    }
    with runtime.db.connect() as conn:
        row = conn.execute("SELECT id FROM lenses WHERE id = ?", (lens_v1["id"],)).fetchone()
        assert row is None

    # Create a second custom lens and reference it from a historical run
    created_ref = client.post(
        "/v1/lenses",
        headers=headers,
        json={
            "key": "weekly_brief",
            "title": "Resumo Semanal",
            "description": "Primeira versão",
            "prompt": "Destaque entregas concluídas e bloqueios ativos.",
        },
    )
    assert created_ref.status_code == 201
    ref_v1 = created_ref.json()

    source_id = runtime.sources.create_source(
        kind="local_file",
        title="Fonte Lente",
        permission_basis="owned",
        language="pt",
    )["id"]

    with runtime.db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, language, content_hash, created_at
            ) VALUES ('tr-lens-ref', ?, 'asr', 'pt', 'h-lens-ref', '2026-01-01T00:00:00Z')
            """,
            (source_id,),
        )
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version,
                provider, model, prompt_hash, status, created_at
            ) VALUES (
                'run-lens-ref', ?, 'tr-lens-ref', ?, 1,
                'local', 'llama', 'ph-lens-ref', 'succeeded', '2026-01-01T00:01:00Z'
            )
            """,
            (source_id, ref_v1["id"]),
        )

    # Referenced custom lens creates version 2 and disables version 1
    patched_v2 = client.patch(
        f"/v1/lenses/{ref_v1['id']}",
        headers=headers,
        json={
            "title": "Resumo Semanal v2",
            "description": "Segunda versão",
            "prompt": "Destaque entregas concluídas, métricas e bloqueios.",
        },
    )
    assert patched_v2.status_code == 200
    ref_v2 = patched_v2.json()
    assert ref_v2["id"] != ref_v1["id"]
    assert ref_v2["key"] == "weekly_brief"
    assert ref_v2["version"] == 2
    assert ref_v2["title"] == "Resumo Semanal v2"
    assert ref_v2["is_custom"] is True

    # GET /v1/lenses hides disabled v1 and shows v2
    listed_ids = {item["id"] for item in client.get("/v1/lenses", headers=headers).json()}
    assert ref_v2["id"] in listed_ids
    assert ref_v1["id"] not in listed_ids

    # Attach a run to v2 as well, then delete -> soft disable
    with runtime.db.connect() as conn:
        conn.execute(
            """
            INSERT INTO runs (
                id, source_id, transcript_id, lens_id, lens_version,
                provider, model, prompt_hash, status, created_at
            ) VALUES (
                'run-lens-ref-v2', ?, 'tr-lens-ref', ?, 2,
                'local', 'llama', 'ph-lens-ref-v2', 'succeeded', '2026-01-01T00:02:00Z'
            )
            """,
            (source_id, ref_v2["id"]),
        )

    deleted_soft = client.delete(f"/v1/lenses/{ref_v2['id']}", headers=headers)
    assert deleted_soft.status_code == 200
    assert deleted_soft.json() == {
        "id": ref_v2["id"],
        "deleted": True,
    }
    listed_after = {item["id"] for item in client.get("/v1/lenses", headers=headers).json()}
    assert ref_v2["id"] not in listed_after
    with runtime.db.connect() as conn:
        row = conn.execute("SELECT enabled FROM lenses WHERE id = ?", (ref_v2["id"],)).fetchone()
        assert row is not None
        assert int(row["enabled"]) == 0
