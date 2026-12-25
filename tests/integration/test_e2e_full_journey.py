"""Teste E2E da jornada do Destilador e empacotamento Android.

ACs realmente exercitados neste módulo (com ASR e LLM via mocks determinísticos na CI):
- AC-01, AC-02: preflight, upload MP3/SRT e deduplicação (409 existing_source_id).
- AC-03, AC-05, AC-06: pipeline WorkerEngine com 2 lentes e reuso de transcrição sem novo ASR.
- AC-10, AC-11: busca FTS5 com fallback lexical, Q&A com citações e insuficiência de evidência.
- AC-12, AC-19: exportação md/json/txt/srt sem vazamento de paths e integrações off (403).
- AC-13, AC-16: backup, restore em staging (revoga sessões), exclusão e busca pós-delete.
- AC-17: pareamento Android de uso único, autenticação Bearer e revogação de sessão.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from packages.providers.asr import AsrSegment, MockAsrBackend
from packages.providers.llm import MockLlmAdapter
from packages.storage.db import Database
from services.api.app import create_app
from services.worker.engine import WorkerEngine
from services.worker.main import build_stage_handlers

_REPO_ROOT = Path(__file__).resolve().parents[2]
_FIXTURES_DIR = _REPO_ROOT / "tests" / "fixtures" / "f0"
_TECH_MP3 = _FIXTURES_DIR / "pt_tecnica.mp3"
_SAMPLE_SRT = _FIXTURES_DIR / "sample_pt.srt"
_PACKAGE_ANDROID_PS1 = _REPO_ROOT / "scripts" / "package_android.ps1"


def _auth_header(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def test_e2e_full_journey_ac01_to_ac19(tmp_path: Path, monkeypatch: Any) -> None:
    """Executa a jornada ponta a ponta com API FastAPI real + WorkerEngine e mocks locais."""
    data_dir = tmp_path / "data"
    bootstrap_token = "e2e-tok"

    asr_backend = MockAsrBackend(
        default_segments=[
            AsrSegment(
                start_ms=0,
                end_ms=4_500,
                text="Arquitetura local SQLite com FTS5 e evidências canônicas verificáveis.",
            ),
            AsrSegment(
                start_ms=4_500,
                end_ms=9_500,
                text=(
                    "Validar schema antes de persistir dados e reutilizar "
                    "transcrição sem novo ASR."
                ),
            ),
        ]
    )
    llm_adapter = MockLlmAdapter(mode="valid", model_name="mock-e2e-v1")

    monkeypatch.setattr("services.worker.main._build_asr_backend", lambda: asr_backend)
    monkeypatch.setattr("services.worker.main._build_llm_adapter", lambda: llm_adapter)

    app = create_app(data_dir=data_dir, bootstrap_token=bootstrap_token)
    client = TestClient(app)

    # 1. Pareamento Android privado e revogável (AC-17)
    pair_code_resp = client.post(
        "/v1/auth/pairing/code",
        json={"ttl_seconds": 300},
        headers=_auth_header(bootstrap_token),
    )
    assert pair_code_resp.status_code == 201
    pair_code = pair_code_resp.json()["code"]

    exchange_resp = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": pair_code, "device_name": "android-e2e"},
    )
    assert exchange_resp.status_code == 201
    session_payload = exchange_resp.json()
    android_session_id = session_payload["id"]
    android_token = session_payload["token"]
    android_headers = _auth_header(android_token)

    # Uso único: tentar trocar o mesmo código novamente falha
    reuse_resp = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": pair_code, "device_name": "android-replay"},
    )
    assert reuse_resp.status_code == 401

    # Token pareado autentica chamadas
    health_resp = client.get("/v1/health")
    assert health_resp.status_code == 200
    sources_check = client.get("/v1/sources", headers=android_headers)
    assert sources_check.status_code == 200

    # 2. Ingestão + Preflight + Deduplicação (AC-01, AC-02)
    preflight_resp = client.post(
        "/v1/sources/preflight",
        json={
            "kind": "local_file",
            "filename": _TECH_MP3.name,
            "size_bytes": _TECH_MP3.stat().st_size,
            "language": "pt-BR",
            "permission_confirmed": True,
        },
        headers=android_headers,
    )
    assert preflight_resp.status_code == 200
    assert preflight_resp.json().get("supported") is True

    with _TECH_MP3.open("rb") as fh:
        upload_mp3_resp = client.post(
            "/v1/sources/upload",
            files={"file": (_TECH_MP3.name, fh, "audio/mpeg")},
            data={
                "title": "Aula Arquitetura Local",
                "language": "pt-BR",
                "permission_basis": "own_content",
                "permission_confirmed": "true",
            },
            headers=android_headers,
        )
    assert upload_mp3_resp.status_code == 201
    mp3_source_id = upload_mp3_resp.json()["source_id"]
    assert upload_mp3_resp.json()["asr_required"] is True

    # Duplicata deve retornar 409 com existing_source_id
    with _TECH_MP3.open("rb") as fh:
        dup_resp = client.post(
            "/v1/sources/upload",
            files={"file": (_TECH_MP3.name, fh, "audio/mpeg")},
            data={
                "title": "Aula Duplicada",
                "language": "pt-BR",
                "permission_basis": "own_content",
                "permission_confirmed": "true",
            },
            headers=android_headers,
        )
    assert dup_resp.status_code == 409
    assert dup_resp.json()["existing_source_id"] == mp3_source_id

    # Legenda SRT não requer ASR
    with _SAMPLE_SRT.open("rb") as fh:
        upload_srt_resp = client.post(
            "/v1/sources/upload",
            files={"file": (_SAMPLE_SRT.name, fh, "text/plain")},
            data={
                "title": "Legenda PT Referencia",
                "language": "pt-BR",
                "permission_basis": "own_content",
                "permission_confirmed": "true",
            },
            headers=android_headers,
        )
    assert upload_srt_resp.status_code == 201
    srt_data = upload_srt_resp.json()
    srt_source_id = srt_data["source_id"]
    assert srt_data["asr_required"] is False

    # 3. Pipeline Worker + 2 Lentes sem novo ASR (AC-03, AC-05, AC-06)
    db = Database(data_dir / "destilador.db")
    engine = WorkerEngine(db=db, stage_handlers=build_stage_handlers(db, data_dir))

    distill_resp_1 = client.post(
        f"/v1/sources/{mp3_source_id}/distill",
        json={"lens_ids": ["technical", "practical"], "reuse_transcript": True},
        headers=android_headers,
    )
    assert distill_resp_1.status_code == 202
    job_id_1 = distill_resp_1.json()["job_id"]

    job_done_1 = engine.run_once(worker_id="e2e-worker")
    assert job_done_1 is not None
    assert job_done_1["id"] == job_id_1
    assert job_done_1["state"] == "succeeded"
    assert len(asr_backend.calls) >= 1
    asr_calls_after_first = len(asr_backend.calls)

    insights_resp = client.get(
        f"/v1/sources/{mp3_source_id}/insights",
        headers=android_headers,
    )
    assert insights_resp.status_code == 200
    insights_payload = insights_resp.json()
    assert len(insights_payload["items"]) >= 2
    assert isinstance(insights_payload["relevance_map"], list)
    assert len(insights_payload["relevance_map"]) >= 1
    for item in insights_payload["items"]:
        assert item["status"] == "valid"
        assert len(item["evidence"]) >= 1
        assert "segment_id" in item["evidence"][0]
        assert "start_ms" in item["evidence"][0]

    # Nova destilação com outra lente reutilizando transcrição (zero novo ASR)
    distill_resp_2 = client.post(
        f"/v1/sources/{mp3_source_id}/distill",
        json={"lens_ids": ["knowledge"], "reuse_transcript": True},
        headers=android_headers,
    )
    assert distill_resp_2.status_code == 202
    job_id_2 = distill_resp_2.json()["job_id"]

    job_done_2 = engine.run_once(worker_id="e2e-worker")
    assert job_done_2 is not None
    assert job_done_2["id"] == job_id_2
    assert job_done_2["state"] == "succeeded"
    assert len(asr_backend.calls) == asr_calls_after_first

    # 4. Busca FTS5 + Fallback Lexical + Q&A Citado + Insuficiência (AC-10, AC-11)
    search_resp = client.post(
        "/v1/search",
        json={"query": "Arquitetura SQLite", "vector_enabled": True, "limit": 10},
        headers=android_headers,
    )
    assert search_resp.status_code == 200
    search_data = search_resp.json()
    assert search_data.get("search_mode") == "lexical_fallback"
    assert len(search_data.get("hits", [])) >= 1

    qa_supported = client.post(
        "/v1/qa",
        json={
            "question": "O que foi dito sobre SQLite FTS5 e evidências?",
            "scope_source_ids": [mp3_source_id],
        },
        headers=android_headers,
    )
    assert qa_supported.status_code == 200
    qa_ok = qa_supported.json()
    assert qa_ok["status"] == "answered"
    assert len(qa_ok["references"]) >= 1

    qa_unsupported = client.post(
        "/v1/qa",
        json={
            "question": "Qual o preço do ingresso de ópera em Viena em 1842 xyzzy?",
            "scope_source_ids": [mp3_source_id],
        },
        headers=android_headers,
    )
    assert qa_unsupported.status_code == 200
    qa_miss = qa_unsupported.json()
    assert qa_miss["status"] == "insufficient_evidence"
    assert qa_miss["references"] == []

    # 5. Exportação + Integrações Off (AC-12, AC-19)
    for fmt in ("md", "json", "txt", "srt"):
        exp_resp = client.post(
            "/v1/exports",
            json={
                "source_id": mp3_source_id,
                "format": fmt,
                "include_transcript": False,
                "include_insights": True,
            },
            headers=android_headers,
        )
        assert exp_resp.status_code == 201
        exp_data = exp_resp.json()
        assert "export_id" in exp_data
        # Não vaza path absoluto do servidor
        assert str(tmp_path) not in str(exp_data)

        dl_resp = client.get(
            f"/v1/exports/{exp_data['export_id']}/download",
            headers=android_headers,
        )
        assert dl_resp.status_code == 200
        dl_text = dl_resp.content.decode("utf-8")
        assert len(dl_text) > 0
        assert str(tmp_path) not in dl_text

    integration_resp = client.post(
        "/v1/integrations/lumen/preview",
        json={"source_id": mp3_source_id},
        headers=android_headers,
    )
    assert integration_resp.status_code == 403

    # 6. Backup + Restore em Staging + Exclusão Completa (AC-13, AC-16)
    backup_resp = client.post("/v1/backups", headers=android_headers)
    assert backup_resp.status_code == 201
    backup_info = backup_resp.json()
    backup_filename = backup_info["filename"]
    backup_sha = backup_info.get("db_sha256") or backup_info.get("sha256")

    note_resp = client.post(
        f"/v1/sources/{mp3_source_id}/notes",
        json={"note": "Nota temporaria criada apos backup"},
        headers=android_headers,
    )
    assert note_resp.status_code == 201
    notes_before = client.get(f"/v1/sources/{mp3_source_id}/notes", headers=android_headers).json()
    assert len(notes_before) == 1

    restore_resp = client.post(
        "/v1/backups/restore",
        json={"filename": backup_filename, "expected_sha256": backup_sha},
        headers=android_headers,
    )
    assert restore_resp.status_code == 200
    assert restore_resp.json()["status"] == "restored"

    # M5: restore em staging revoga sessões antigas; token anterior deve falhar com 401
    stale_after_restore = client.get(
        f"/v1/sources/{mp3_source_id}/notes",
        headers=android_headers,
    )
    assert stale_after_restore.status_code == 401

    # Re-pareia dispositivo Android após restore para concluir validação e revogação explícita
    pair_code_2 = client.post(
        "/v1/auth/pairing/code",
        json={"ttl_seconds": 300},
        headers=_auth_header(bootstrap_token),
    ).json()["code"]
    exchange_2 = client.post(
        "/v1/auth/pairing/exchange",
        json={"code": pair_code_2, "device_name": "android-e2e-post-restore"},
    )
    assert exchange_2.status_code == 201
    android_session_id = exchange_2.json()["id"]
    android_headers = _auth_header(exchange_2.json()["token"])

    notes_after = client.get(f"/v1/sources/{mp3_source_id}/notes", headers=android_headers).json()
    assert notes_after == []

    # Exclusão completa da fonte SRT mantendo a fonte MP3 intacta
    del_resp = client.delete(f"/v1/sources/{srt_source_id}", headers=android_headers)
    assert del_resp.status_code == 202

    get_deleted = client.get(f"/v1/sources/{srt_source_id}", headers=android_headers)
    assert get_deleted.status_code == 404

    get_kept = client.get(f"/v1/sources/{mp3_source_id}", headers=android_headers)
    assert get_kept.status_code == 200

    # AC-13: busca pós-exclusão não deve retornar hits da fonte excluída
    search_after_del = client.post(
        "/v1/search",
        json={"query": "Legenda PT Referencia", "vector_enabled": False, "limit": 10},
        headers=android_headers,
    )
    assert search_after_del.status_code == 200
    deleted_hits = [
        hit
        for hit in search_after_del.json().get("hits", [])
        if hit.get("source_id") == srt_source_id
    ]
    assert deleted_hits == []

    # Revogação da sessão Android (AC-17): próxima chamada deve retornar 401
    revoke_resp = client.delete(
        f"/v1/auth/sessions/{android_session_id}",
        headers=_auth_header(bootstrap_token),
    )
    assert revoke_resp.status_code == 200
    assert revoke_resp.json()["revoked"] is True

    after_revoke = client.get("/v1/sources", headers=android_headers)
    assert after_revoke.status_code == 401


@pytest.mark.skipif(sys.platform != "win32", reason="Script PowerShell específico de Windows")
def test_package_android_release_refuses_without_signing_keys() -> None:
    """§15: package_android.ps1 -Mode release sem keystore deve falhar com exit code 2."""
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith("DESTILADOR_ANDROID_KEY") and k.lower() != "psmodulepath"
    }
    proc = subprocess.run(
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(_PACKAGE_ANDROID_PS1),
            "-Mode",
            "release",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 2
    assert "release" in (proc.stdout + proc.stderr).lower()


@pytest.mark.skipif(sys.platform != "win32", reason="Script PowerShell específico de Windows")
def test_package_android_check_only_runs() -> None:
    """Valida que package_android.ps1 -CheckOnly executa com sucesso e checa manifesto/keystores."""
    gradlew_bat = _REPO_ROOT / "apps/client/android/gradlew.bat"
    if not gradlew_bat.exists():
        pytest.skip("gradlew.bat ausente em clone limpo sem flutter pub get / build prévio")

    flutter_bin = Path(
        os.environ.get("FLUTTER_BIN", r"C:\Users\notefael\tools\flutter\bin\flutter.bat")
    )
    if not flutter_bin.is_file() and shutil.which("flutter") is None:
        pytest.skip(f"Flutter não disponível no runner ({flutter_bin})")
    if not flutter_bin.is_file():
        pytest.skip(f"Flutter não disponível em {flutter_bin}")

    env = {k: v for k, v in os.environ.items() if k.lower() != "psmodulepath"}
    proc = subprocess.run(
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(_PACKAGE_ANDROID_PS1),
            "-CheckOnly",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"stdout={proc.stdout}\nstderr={proc.stderr}"
    combined = proc.stdout + proc.stderr
    assert "AndroidManifest INTERNET" in combined
    assert "Seguranca Keystores" in combined
    assert "[OK] Seguranca Keystores" in combined
    assert "[OK] AndroidManifest INTERNET" in combined


@pytest.mark.skipif(sys.platform != "win32", reason="Script PowerShell específico de Windows")
def test_package_android_release_refuses_fake_text_keystore(tmp_path: Path) -> None:
    """H1 / §15: keystore falso de texto em -Mode release -CheckOnly deve falhar com exit code 2."""
    fake_ks = tmp_path / "fake.jks"
    fake_ks.write_text("nao-e-um-keystore-valido", encoding="utf-8")

    env = {k: v for k, v in os.environ.items() if k.lower() != "psmodulepath"}
    env["DESTILADOR_ANDROID_KEYSTORE"] = str(fake_ks)
    env["DESTILADOR_ANDROID_KEYSTORE_PASSWORD"] = "changeit"
    env["DESTILADOR_ANDROID_KEY_ALIAS"] = "destilador"
    env["DESTILADOR_ANDROID_KEY_PASSWORD"] = "changeit"

    proc = subprocess.run(
        [
            "powershell",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(_PACKAGE_ANDROID_PS1),
            "-Mode",
            "release",
            "-CheckOnly",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 2, f"stdout={proc.stdout}\nstderr={proc.stderr}"
