"""Testes unitários e de API para anti-SSRF (DNS/redirect), parser RSS/XXE e POST /v1/sources."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.url_rss import (
    SUPPORTED_UNSUPPORTED_MESSAGE,
    parse_rss_enclosures,
    safe_fetch_with_redirects,
    validate_safe_public_url,
)
from packages.storage.db import Database
from services.api.routes_sources_url import create_sources_url_router


def _public_resolver(_host: str) -> list[str]:
    return ["93.184.216.34"]


def _make_test_app(
    tmp_path: Path,
    resolver=_public_resolver,
    allowed_hosts: set[str] | None = None,
) -> tuple[FastAPI, Database]:
    db = Database(tmp_path / "destilador.sqlite")
    db.migrate()

    app = FastAPI()

    @app.exception_handler(DestiladorError)
    async def handle_domain_error(_request, exc: DestiladorError) -> JSONResponse:
        return JSONResponse(
            status_code=exc.status_code,
            content={
                "error": {
                    "code": exc.code,
                    "message": exc.message,
                    "retryable": exc.retryable,
                }
            },
        )

    def fake_auth() -> dict[str, str]:
        return {"id": "test-session"}

    app.include_router(
        create_sources_url_router(
            db=db,
            auth_dep=fake_auth,
            resolver=resolver,
            allowed_hosts=allowed_hosts,
        )
    )
    return app, db


@pytest.mark.parametrize(
    "bad_url",
    [
        "http://example.com/audio.mp3",
        "file:///etc/passwd",
        "ftp://example.com/audio.mp3",
        "gopher://example.com/1",
        "javascript:alert(1)",
        "data:text/plain;base64,SGVsbG8=",
        "https://user:pass@example.com/audio.mp3",
        "https://localhost/audio.mp3",
        "https://api.internal/audio.mp3",
        "https://printer.local/audio.mp3",
        "https://127.0.0.1/a.mp3",
        "https://169.254.169.254/latest/meta-data",
        "https://[::1]/a.mp3",
        "https://0.0.0.0/a.mp3",
    ],
)
def test_validate_safe_public_url_blocks_ssrf_schemes_and_ips(bad_url: str) -> None:
    with pytest.raises(DestiladorError) as exc_info:
        validate_safe_public_url(bad_url, resolver=_public_resolver)
    assert exc_info.value.code == ErrorCode.FORBIDDEN
    assert exc_info.value.status_code == 403


@pytest.mark.parametrize(
    "private_ip",
    [
        "10.0.0.5",
        "100.64.0.1",
        "100.100.100.200",
        "172.16.0.10",
        "192.168.1.1",
        "fe80::1",
        "fec0::1",
    ],
)
def test_validate_safe_public_url_blocks_private_dns_resolution(private_ip: str) -> None:
    with pytest.raises(DestiladorError) as exc_info:
        validate_safe_public_url(
            "https://media.example.com/ep1.mp3",
            resolver=lambda _host: [private_ip],
        )
    assert exc_info.value.code == ErrorCode.FORBIDDEN
    assert exc_info.value.status_code == 403


def test_validate_safe_public_url_normalizes_and_preserves_essential_query() -> None:
    normalized = validate_safe_public_url(
        "HTTPS://EXAMPLE.COM:443/watch?v=abc123&utm_source=news&utm_medium=email&fbclid=xyz#frag",
        resolver=_public_resolver,
    )
    assert normalized == "https://example.com/watch?v=abc123"


@pytest.mark.parametrize(
    "redirect_target",
    [
        "https://169.254.169.254/secret",
        "https://127.0.0.1:8765/v1/settings",
        "http://example.com/downgrade.mp3",
    ],
)
def test_safe_fetch_blocks_ssrf_via_redirect(redirect_target: str) -> None:
    calls: list[str] = []

    def fake_fetcher(url: str, _timeout_s: float, _max_bytes: int):
        calls.append(url)
        return 302, {"Location": redirect_target}, b""

    with pytest.raises(DestiladorError) as exc_info:
        safe_fetch_with_redirects(
            "https://public.example.com/start.mp3",
            fetcher=fake_fetcher,
            resolver=_public_resolver,
        )

    assert exc_info.value.code == ErrorCode.FORBIDDEN
    assert exc_info.value.status_code == 403
    assert calls == ["https://public.example.com/start.mp3"]


def test_safe_fetch_follows_safe_redirect_and_enforces_size_limit() -> None:
    def fake_fetcher(url: str, _timeout_s: float, _max_bytes: int):
        if "start" in url:
            return 302, {"Location": "https://cdn.example.com/final.mp3"}, b""
        return 200, {"Content-Type": "audio/mpeg"}, b"0123456789"

    final_url, body, headers = safe_fetch_with_redirects(
        "https://public.example.com/start.mp3",
        fetcher=fake_fetcher,
        resolver=_public_resolver,
        max_bytes=16,
    )
    assert final_url == "https://cdn.example.com/final.mp3"
    assert body == b"0123456789"
    assert headers["content-type"] == "audio/mpeg"

    with pytest.raises(DestiladorError) as exc_info:
        safe_fetch_with_redirects(
            "https://public.example.com/start.mp3",
            fetcher=fake_fetcher,
            resolver=_public_resolver,
            max_bytes=5,
        )
    assert exc_info.value.code == ErrorCode.PAYLOAD_TOO_LARGE
    assert exc_info.value.status_code == 413


def test_parse_rss_enclosures_valid_fixture() -> None:
    xml_bytes = b"""<?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
      <channel>
        <title>Podcast Teste</title>
        <item>
          <title>Episodio 1</title>
          <guid>ep-001</guid>
          <itunes:duration>01:02:03</itunes:duration>
          <enclosure url="https://cdn.example.com/ep1.mp3?utm_source=feed" type="audio/mpeg" />
        </item>
      </channel>
    </rss>
    """
    episodes = parse_rss_enclosures(xml_bytes, resolver=_public_resolver)
    assert len(episodes) == 1
    assert episodes[0] == {
        "title": "Episodio 1",
        "enclosure_url": "https://cdn.example.com/ep1.mp3",
        "mime_type": "audio/mpeg",
        "duration_ms": 3_723_000,
        "guid": "ep-001",
    }


def test_parse_rss_enclosures_rejects_xxe_and_private_enclosure() -> None:
    xxe_xml = b"""<?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE rss [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
    <rss version="2.0"><channel><item><title>&xxe;</title></item></channel></rss>
    """
    with pytest.raises(DestiladorError) as exc_xxe:
        parse_rss_enclosures(xxe_xml, resolver=_public_resolver)
    assert exc_xxe.value.code == ErrorCode.VALIDATION_ERROR
    assert exc_xxe.value.status_code == 422

    private_enclosure_xml = b"""<?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0">
      <channel>
        <item>
          <title>Interno</title>
          <enclosure url="https://127.0.0.1/secret.mp3" type="audio/mpeg" />
        </item>
      </channel>
    </rss>
    """
    with pytest.raises(DestiladorError) as exc_ssrf:
        parse_rss_enclosures(private_enclosure_xml, resolver=_public_resolver)
    assert exc_ssrf.value.code == ErrorCode.FORBIDDEN
    assert exc_ssrf.value.status_code == 403


def test_post_sources_url_create_dedup_unsupported_and_ssrf(tmp_path: Path) -> None:
    app, db = _make_test_app(tmp_path)
    client = TestClient(app)

    # 1. Criação válida de fonte URL
    resp_ok = client.post(
        "/v1/sources",
        json={
            "kind": "url",
            "url": "https://cdn.example.com/aula.mp3?utm_source=app",
            "title": "Aula de Arquitetura",
            "language": "pt",
            "permission_basis": "user_confirmed",
            "permission_confirmed": True,
            "external_id": "aula-001",
        },
    )
    assert resp_ok.status_code == 201
    created = resp_ok.json()
    assert created["canonical_url"] == "https://cdn.example.com/aula.mp3"
    assert created["kind"] == "url"
    assert created["title"] == "Aula de Arquitetura"
    assert created["language"] == "pt"
    source_id = created["source_id"]

    # 2. Deduplicação -> 409 CONFLICT com existing_source_id
    resp_dup = client.post(
        "/v1/sources",
        json={
            "kind": "url",
            "url": "https://cdn.example.com/aula.mp3",
            "title": "Aula Repetida",
            "language": "pt",
            "permission_confirmed": True,
        },
    )
    assert resp_dup.status_code == 409
    assert resp_dup.json()["error"]["code"] == ErrorCode.CONFLICT
    assert "request_id" in resp_dup.json()["error"]
    assert resp_dup.json()["existing_source_id"] == source_id

    # 3. Criação válida de fonte RSS
    resp_rss = client.post(
        "/v1/sources",
        json={
            "kind": "rss",
            "url": "https://podcasts.example.com/feed.xml",
            "title": "Feed Engenharia",
            "language": "pt",
            "permission_confirmed": True,
        },
    )
    assert resp_rss.status_code == 201
    assert resp_rss.json()["kind"] == "rss"

    # 4. URL não suportada -> 422 SOURCE_UNSUPPORTED com alternativa manual
    resp_unsup = client.post(
        "/v1/sources",
        json={
            "kind": "url",
            "url": "https://stream.example.com/members/video",
            "title": "Video Restrito",
            "language": "pt",
            "permission_confirmed": True,
        },
    )
    assert resp_unsup.status_code == 422
    assert resp_unsup.json()["error"]["code"] == ErrorCode.SOURCE_UNSUPPORTED
    assert resp_unsup.json()["error"]["message"] == SUPPORTED_UNSUPPORTED_MESSAGE

    # 5. SSRF -> 403 FORBIDDEN sem gravar no banco
    resp_ssrf = client.post(
        "/v1/sources",
        json={
            "kind": "url",
            "url": "https://169.254.169.254/latest/meta-data/audio.mp3",
            "title": "Metadata",
            "language": "pt",
            "permission_confirmed": True,
        },
    )
    assert resp_ssrf.status_code == 403
    assert resp_ssrf.json()["error"]["code"] == ErrorCode.FORBIDDEN

    # 6. Sem confirmação de permissão -> 422 VALIDATION_ERROR
    resp_perm = client.post(
        "/v1/sources",
        json={
            "kind": "url",
            "url": "https://cdn.example.com/outro.mp3",
            "title": "Sem Permissão",
            "language": "pt",
            "permission_confirmed": False,
        },
    )
    assert resp_perm.status_code == 422

    with db.connect() as conn:
        count = conn.execute("SELECT COUNT(*) FROM sources").fetchone()[0]
    assert count == 2


def test_safe_fetch_rejects_http_404_and_uses_trust_env_false_m13(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    import packages.providers.url_rss as url_rss

    # Rejeita HTTP 404 com DestiladorError explícito
    def not_found_fetcher(_url: str, _timeout_s: float, _max_bytes: int):
        return 404, {"Content-Type": "text/plain"}, b"not found"

    with pytest.raises(DestiladorError) as exc_info:
        safe_fetch_with_redirects(
            "https://cdn.example.com/missing.mp3",
            fetcher=not_found_fetcher,
            resolver=_public_resolver,
        )
    assert exc_info.value.code == ErrorCode.NOT_FOUND
    assert exc_info.value.status_code == 404

    # Verifica trust_env=False, IP pinado, Host header e sni_hostname no _default_fetcher
    captured: dict[str, object] = {}

    class _FakeResponse:
        status_code = 200
        headers = {"Content-Type": "audio/mpeg"}

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def iter_bytes(self):
            yield b"ok"

    class _FakeClient:
        def __init__(self, **kwargs):
            captured["client_kwargs"] = kwargs

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def stream(self, method: str, url: str, headers=None, extensions=None):
            captured["method"] = method
            captured["url"] = url
            captured["headers"] = headers
            captured["extensions"] = extensions
            return _FakeResponse()

    monkeypatch.setattr(url_rss.httpx, "Client", _FakeClient)

    final_url, body, _headers = safe_fetch_with_redirects(
        "https://cdn.example.com/ep1.mp3",
        resolver=lambda _host: ["93.184.216.34"],
    )
    assert final_url == "https://cdn.example.com/ep1.mp3"
    assert body == b"ok"
    assert captured["client_kwargs"]["trust_env"] is False
    assert captured["client_kwargs"]["follow_redirects"] is False
    assert captured["url"] == "https://93.184.216.34/ep1.mp3"
    assert captured["headers"] == {"Host": "cdn.example.com"}
    assert captured["extensions"] == {"sni_hostname": "cdn.example.com"}


def test_safe_stream_to_tempfile_pins_ip_handles_redirects_and_blocks_ssrf(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import packages.providers.url_rss as url_rss
    from packages.providers.url_rss import safe_stream_to_tempfile

    calls: list[dict[str, object]] = []

    class _FakeResp:
        def __init__(self, status_code: int, headers: dict[str, str], chunks: list[bytes]) -> None:
            self.status_code = status_code
            self.headers = headers
            self._chunks = chunks

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def iter_bytes(self):
            yield from self._chunks

    responses: list[_FakeResp] = [
        _FakeResp(302, {"Location": "/final.mp3"}, []),
        _FakeResp(200, {"Content-Type": "audio/mpeg"}, [b"hello ", b"world"]),
    ]

    class _FakeClient:
        def __init__(self, **kwargs):
            _ = kwargs

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def stream(self, method: str, url: str, headers=None, extensions=None):
            calls.append(
                {
                    "method": method,
                    "url": url,
                    "headers": headers,
                    "extensions": extensions,
                }
            )
            return responses.pop(0)

    monkeypatch.setattr(url_rss.httpx, "Client", _FakeClient)

    final_url, temp_path, _sha, total_bytes, _head, headers = safe_stream_to_tempfile(
        "https://cdn.example.com:8443/start.mp3",
        temp_dir=tmp_path,
        resolver=lambda _host: ["2606:2800:220:1:248:1893:25c8:1946"],
        max_bytes=1024,
    )
    assert final_url == "https://cdn.example.com:8443/final.mp3"
    assert total_bytes == 11
    assert temp_path.read_bytes() == b"hello world"
    assert headers["content-type"] == "audio/mpeg"
    assert len(calls) == 2
    assert calls[0]["url"] == "https://[2606:2800:220:1:248:1893:25c8:1946]:8443/start.mp3"
    assert calls[0]["headers"] == {"Host": "cdn.example.com:8443"}
    assert calls[0]["extensions"] == {"sni_hostname": "cdn.example.com"}

    # Missing Location header -> 422 VALIDATION_ERROR
    responses.append(_FakeResp(302, {}, []))
    with pytest.raises(DestiladorError) as exc_missing_loc:
        safe_stream_to_tempfile(
            "https://cdn.example.com/no-loc",
            temp_dir=tmp_path,
            resolver=_public_resolver,
        )
    assert exc_missing_loc.value.code == ErrorCode.VALIDATION_ERROR

    # Redirect loop exceeding max_redirects -> 403 FORBIDDEN
    responses.extend([_FakeResp(302, {"Location": "https://cdn.example.com/loop"}, [])] * 3)
    with pytest.raises(DestiladorError) as exc_loop:
        safe_stream_to_tempfile(
            "https://cdn.example.com/loop",
            temp_dir=tmp_path,
            resolver=_public_resolver,
            max_redirects=2,
        )
    assert exc_loop.value.code == ErrorCode.FORBIDDEN

    # Redirect to private IP -> 403 FORBIDDEN
    responses.clear()
    responses.append(_FakeResp(302, {"Location": "http://127.0.0.1/secret"}, []))
    with pytest.raises(DestiladorError) as exc_ssrf:
        safe_stream_to_tempfile(
            "https://cdn.example.com/ssrf",
            temp_dir=tmp_path,
            resolver=_public_resolver,
        )
    assert exc_ssrf.value.code == ErrorCode.FORBIDDEN
    assert exc_ssrf.value.status_code == 403
