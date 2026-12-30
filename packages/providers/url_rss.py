"""Adaptadores URL/RSS autorizados, proteção anti-SSRF (DNS/redirect) e parser seguro."""

from __future__ import annotations

import asyncio
import hashlib
import ipaddress
import os
import re
import socket
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import Any
from urllib.parse import parse_qsl, urlencode, urljoin, urlsplit, urlunsplit

import httpx

from packages.domain.errors import DestiladorError, ErrorCode

SUPPORTED_UNSUPPORTED_MESSAGE = (
    "URL não suportada ou restrita. Importe um arquivo local ou legenda autorizada (SRT/VTT)."
)

ALLOWED_MEDIA_SUFFIXES: frozenset[str] = frozenset(
    {".mp3", ".wav", ".ogg", ".m4a", ".mp4", ".vtt", ".srt"}
)

ALLOWED_RSS_SUFFIXES: frozenset[str] = frozenset({".rss", ".xml", ".atom"})

_BLOCKED_HOSTNAME_SUFFIXES: tuple[str, ...] = (".localhost", ".local", ".internal")
_CGNAT_NETWORK = ipaddress.ip_network("100.64.0.0/10")
_IPV6_SITE_LOCAL_NETWORK = ipaddress.ip_network("fec0::/10")
_REDIRECT_STATUS_CODES: frozenset[int] = frozenset({301, 302, 303, 307, 308})
_TRACKING_PARAM_NAMES: frozenset[str] = frozenset({"fbclid", "gclid"})
_XXE_PATTERN = re.compile(rb"<!\s*(?:doctype|entity)\b", re.IGNORECASE)
_XXE_TEXT_PATTERN = re.compile(r"<!\s*(?:doctype|entity)\b", re.IGNORECASE)
_RSS_PATH_HINT_RE = re.compile(r"(?:^|/)(?:rss|feed|podcast|atom)(?:/|$|\.)", re.IGNORECASE)

ResolverFn = Callable[[str], list[str]]
FetcherFn = Callable[[str, float, int], Any]
AsyncFetcherFn = Callable[[str, float, int], Awaitable[tuple[int, dict[str, str], bytes]]]


def _default_resolve(hostname: str) -> list[str]:
    """Resolve hostname via DNS do sistema retornando lista única de IPs."""
    try:
        infos = socket.getaddrinfo(hostname, 443, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            f"Não foi possível resolver o host '{hostname}'.",
            status_code=403,
        ) from exc

    ips: list[str] = []
    for info in infos:
        sockaddr = info[4]
        if sockaddr and sockaddr[0] not in ips:
            ips.append(str(sockaddr[0]))
    return ips


def make_cached_resolver(resolver: ResolverFn | None = None) -> ResolverFn:
    """Cria um resolver DNS thread-safe com cache e deduplicação por host."""
    base_resolver = resolver or _default_resolve
    cache: dict[str, tuple[list[str] | None, Exception | None]] = {}
    in_flight: dict[str, threading.Event] = {}
    lock = threading.Lock()

    def _cached(hostname: str) -> list[str]:
        key = hostname.lower().strip().rstrip(".")
        while True:
            with lock:
                if key in cache:
                    ips, err = cache[key]
                    if err is not None:
                        raise err
                    assert ips is not None
                    return list(ips)
                event = in_flight.get(key)
                if event is None:
                    event = threading.Event()
                    in_flight[key] = event
                    is_owner = True
                else:
                    is_owner = False

            if not is_owner:
                event.wait()
                continue

            try:
                resolved = list(base_resolver(hostname))
            except Exception as exc:
                with lock:
                    cache[key] = (None, exc)
                    in_flight.pop(key, None)
                    event.set()
                raise
            else:
                with lock:
                    cache[key] = (resolved, None)
                    in_flight.pop(key, None)
                    event.set()
                return list(resolved)

    return _cached


def _is_forbidden_ip(raw_ip: str) -> bool:
    """Retorna True para IP privado, loopback, link-local, multicast, reservado ou unspecified."""
    try:
        ip = ipaddress.ip_address(raw_ip.strip())
    except ValueError:
        return True

    if isinstance(ip, ipaddress.IPv6Address):
        if ip.ipv4_mapped is not None:
            return _is_forbidden_ip(str(ip.ipv4_mapped))
        if ip in _IPV6_SITE_LOCAL_NETWORK or ip.is_site_local:
            return True

    if isinstance(ip, ipaddress.IPv4Address) and ip in _CGNAT_NETWORK:
        return True

    return (
        ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_multicast
        or ip.is_reserved
        or ip.is_unspecified
    )


def _normalize_query(query: str) -> str:
    """Remove parâmetros de rastreamento (utm_*, fbclid, gclid) preservando os demais."""
    if not query:
        return ""
    kept: list[tuple[str, str]] = []
    for key, value in parse_qsl(query, keep_blank_values=True):
        lowered = key.lower()
        if lowered.startswith("utm_") or lowered in _TRACKING_PARAM_NAMES:
            continue
        kept.append((key, value))
    return urlencode(kept, doseq=True)


def _normalize_host_for_url(hostname: str, port: int | None) -> str:
    """Monta netloc normalizado omitindo porta padrão 443."""
    formatted = f"[{hostname}]" if ":" in hostname else hostname
    if port is not None and port != 443:
        return f"{formatted}:{port}"
    return formatted


def _resolve_and_validate_url(
    url: str,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> tuple[str, list[str]]:
    """Valida URL contra SSRF (§10, AC-14) e retorna `(url_normalizada, ips_validados)`."""
    if not isinstance(url, str):
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "URL inválida.",
            status_code=403,
        )
    candidate = url.strip()
    if not candidate or any(ch in candidate for ch in ("\x00", "\r", "\n")):
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "URL ausente ou contém caracteres de controle.",
            status_code=403,
        )

    parsed = urlsplit(candidate)
    if parsed.scheme.lower() != "https":
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "Apenas URLs com esquema https são permitidas.",
            status_code=403,
        )

    if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "URLs com credenciais embutidas não são permitidas.",
            status_code=403,
        )

    hostname = (parsed.hostname or "").lower().rstrip(".")
    if not hostname:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "URL sem hostname válido.",
            status_code=403,
        )

    if hostname == "localhost" or any(hostname.endswith(sfx) for sfx in _BLOCKED_HOSTNAME_SUFFIXES):
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "Acesso a hosts locais ou internos é bloqueado.",
            status_code=403,
        )

    try:
        port = parsed.port
    except ValueError as exc:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "Porta inválida na URL.",
            status_code=403,
        ) from exc

    # Valida IP literal diretamente ou resolve via DNS.
    is_literal_ip = False
    try:
        ipaddress.ip_address(hostname)
        is_literal_ip = True
    except ValueError:
        is_literal_ip = False

    if is_literal_ip:
        resolved_ips = [hostname]
    else:
        resolve_fn = resolver or _default_resolve
        resolved_ips = resolve_fn(hostname)
        if not resolved_ips:
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Host não resolveu para nenhum endereço IP público.",
                status_code=403,
            )

    for raw_ip in resolved_ips:
        if _is_forbidden_ip(raw_ip):
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Destino bloqueado por proteção anti-SSRF (IP privado, loopback ou reservado).",
                status_code=403,
            )

    if allowed_hosts:
        normalized_allow = {h.lower().strip().rstrip(".") for h in allowed_hosts if h.strip()}
        if hostname not in normalized_allow:
            raise DestiladorError(
                ErrorCode.SOURCE_UNSUPPORTED,
                SUPPORTED_UNSUPPORTED_MESSAGE,
                status_code=422,
            )

    netloc = _normalize_host_for_url(hostname, port)
    path = parsed.path or "/"
    query = _normalize_query(parsed.query)
    return urlunsplit(("https", netloc, path, query, "")), resolved_ips


def validate_safe_public_url(
    url: str,
    resolver: ResolverFn | None = None,
    allowed_hosts: set[str] | None = None,
) -> str:
    """Valida URL contra SSRF (§10, AC-14) e retorna a URL normalizada.

    Regras obrigatórias:
    - Apenas esquema `https`.
    - Proíbe credenciais embutidas (`user:pass@host`).
    - Proíbe `localhost`, `.local`, `.internal`.
    - Resolve DNS e bloqueia IPs privados, loopback, link-local/metadata,
      site-local IPv6, multicast, reservado e unspecified.
    - Quando `allowed_hosts` é fornecido, restringe ao conjunto informado.
    """
    normalized_url, _ = _resolve_and_validate_url(
        url,
        resolver=resolver,
        allowed_hosts=allowed_hosts,
    )
    return normalized_url


def _build_pinned_request(
    url: str,
    pinned_ip: str | None,
) -> tuple[str, dict[str, str], dict[str, Any]]:
    """Constrói URL, headers e extensões TLS/SNI para requisição com IP fixado."""
    parsed = urlsplit(url)
    hostname = (parsed.hostname or "").lower().rstrip(".")
    port = parsed.port

    request_url = url
    headers_out: dict[str, str] = {}
    extensions: dict[str, Any] = {}

    if pinned_ip:
        pinned_netloc = _normalize_host_for_url(pinned_ip, port)
        request_url = urlunsplit(
            (parsed.scheme, pinned_netloc, parsed.path or "/", parsed.query, "")
        )
        headers_out["Host"] = parsed.netloc
        if hostname:
            extensions["sni_hostname"] = hostname

    return request_url, headers_out, extensions


def _resolve_next_redirect(
    current_url: str,
    headers: dict[str, str],
    redirects: int,
    max_redirects: int,
    resolver: ResolverFn | None,
) -> tuple[str, list[str]]:
    """Valida limite de redirects, cabeçalho Location e segurança SSRF do destino."""
    if redirects >= max_redirects:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "Número máximo de redirecionamentos excedido.",
            status_code=403,
        )
    location = headers.get("location")
    if not location:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Resposta de redirecionamento sem cabeçalho Location.",
            status_code=422,
        )
    next_url = urljoin(current_url, location.strip())
    return _resolve_and_validate_url(next_url, resolver=resolver)


def _default_fetcher(
    url: str,
    timeout_s: float,
    max_bytes: int,
    pinned_ip: str | None = None,
) -> tuple[int, dict[str, str], bytes]:
    """Busca URL via httpx sem seguir redirects, sem proxy de env e com IP fixado."""
    request_url, headers_out, extensions = _build_pinned_request(url, pinned_ip)

    with httpx.Client(follow_redirects=False, timeout=timeout_s, trust_env=False) as client:
        with client.stream(
            "GET", request_url, headers=headers_out, extensions=extensions
        ) as response:
            headers = {k.lower(): v for k, v in response.headers.items()}
            if response.status_code in _REDIRECT_STATUS_CODES:
                return response.status_code, headers, b""

            buffer = bytearray()
            total = 0
            for chunk in response.iter_bytes():
                total += len(chunk)
                if total > max_bytes:
                    raise DestiladorError(
                        ErrorCode.PAYLOAD_TOO_LARGE,
                        f"Resposta excede o limite máximo de {max_bytes} bytes.",
                        status_code=413,
                    )
                buffer.extend(chunk)
            return response.status_code, headers, bytes(buffer)


_ORIG_DEFAULT_FETCHER = _default_fetcher


def _raise_for_http_error(status_code: int) -> None:
    if status_code < 400:
        return
    if status_code == 404:
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            "Recurso remoto não encontrado (HTTP 404).",
            status_code=404,
        )
    if status_code in (401, 403):
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            f"Acesso negado pelo servidor remoto (HTTP {status_code}).",
            status_code=status_code,
        )
    if status_code == 429:
        raise DestiladorError(
            ErrorCode.RATE_LIMITED,
            "Limite de requisições atingido no servidor remoto (HTTP 429).",
            status_code=429,
            retryable=True,
        )
    if status_code >= 500:
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            f"Erro no servidor remoto (HTTP {status_code}).",
            status_code=status_code,
            retryable=True,
        )
    raise DestiladorError(
        ErrorCode.VALIDATION_ERROR,
        f"Falha ao buscar recurso remoto (HTTP {status_code}).",
        status_code=status_code,
    )


def _ensure_allowed_host(url: str, allowed_hosts: frozenset[str] | None) -> None:
    """Bloqueia hosts fora da lista permitida antes de qualquer conexão."""
    if allowed_hosts is None:
        return
    hostname = (urlsplit(url).hostname or "").lower().rstrip(".")
    if hostname not in allowed_hosts:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "O endereço remoto não pertence aos domínios permitidos para esta fonte.",
            status_code=403,
        )


def safe_fetch_with_redirects(
    url: str,
    fetcher: FetcherFn | None = None,
    resolver: ResolverFn | None = None,
    max_redirects: int = 3,
    max_bytes: int = 5 * 1024 * 1024,
    timeout_s: float = 10.0,
    allowed_hosts: frozenset[str] | None = None,
) -> tuple[str, bytes, dict[str, str]]:
    """Executa GET seguro validando DNS/IP na URL inicial e em cada redirect.

    `fetcher`, quando fornecido, recebe `(url, timeout_s, max_bytes)` e deve retornar
    `(status_code, headers, body_bytes)`.

    `allowed_hosts`, quando fornecido, restringe a URL inicial e cada redirect a esses hosts.
    """
    current_url, resolved_ips = _resolve_and_validate_url(url, resolver=resolver)
    _ensure_allowed_host(current_url, allowed_hosts)
    redirects = 0

    while True:
        if fetcher is not None:
            status_code, raw_headers, body = fetcher(current_url, timeout_s, max_bytes)
        else:
            status_code, raw_headers, body = _default_fetcher(
                current_url,
                timeout_s,
                max_bytes,
                pinned_ip=resolved_ips[0] if resolved_ips else None,
            )
        headers = {str(k).lower(): str(v) for k, v in (raw_headers or {}).items()}

        if status_code in _REDIRECT_STATUS_CODES:
            current_url, resolved_ips = _resolve_next_redirect(
                current_url, headers, redirects, max_redirects, resolver
            )
            _ensure_allowed_host(current_url, allowed_hosts)
            redirects += 1
            continue

        _raise_for_http_error(status_code)

        if len(body) > max_bytes:
            raise DestiladorError(
                ErrorCode.PAYLOAD_TOO_LARGE,
                f"Resposta excede o limite máximo de {max_bytes} bytes.",
                status_code=413,
            )

        return current_url, body, headers


class PinnedAsyncHttpPool:
    """Pool de `httpx.AsyncClient` isolado por `(hostname, port)` para reuso seguro de TLS/SNI.

    Quando requisições usam IP fixado (`_build_pinned_request`), dois hostnames distintos
    no mesmo IP de CDN nunca compartilham o mesmo pool de conexões TLS.
    """

    def __init__(
        self,
        *,
        max_connections: int = 16,
        max_keepalive_connections: int = 8,
        transport: httpx.AsyncBaseTransport | None = None,
    ) -> None:
        self._limits = httpx.Limits(
            max_connections=max_connections,
            max_keepalive_connections=max_keepalive_connections,
        )
        self._transport = transport
        self._clients: dict[tuple[str, int], httpx.AsyncClient] = {}

    def get_client(self, url: str) -> httpx.AsyncClient:
        parsed = urlsplit(url)
        host = (parsed.hostname or "").lower().rstrip(".")
        port = parsed.port or 443
        key = (host, port)
        client = self._clients.get(key)
        if client is None:
            kwargs: dict[str, Any] = {
                "follow_redirects": False,
                "trust_env": False,
                "limits": self._limits,
            }
            if self._transport is not None:
                kwargs["transport"] = self._transport
            client = httpx.AsyncClient(**kwargs)
            self._clients[key] = client
        return client

    async def aclose(self) -> None:
        clients = list(self._clients.values())
        self._clients.clear()
        for client in clients:
            await client.aclose()

    async def __aenter__(self) -> PinnedAsyncHttpPool:
        return self

    async def __aexit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        await self.aclose()


async def _default_async_fetcher(
    url: str,
    timeout_s: float,
    max_bytes: int,
    *,
    pinned_ip: str | None = None,
    client: httpx.AsyncClient | None = None,
    pool: PinnedAsyncHttpPool | None = None,
    deadline: float | None = None,
) -> tuple[int, dict[str, str], bytes]:
    """Busca assíncrona via httpx sem redirects, sem proxy de env e com IP fixado."""
    request_url, headers_out, extensions = _build_pinned_request(url, pinned_ip)
    owns_client = False
    active_client = client
    if active_client is None and pool is not None:
        active_client = pool.get_client(url)
    if active_client is None:
        active_client = httpx.AsyncClient(follow_redirects=False, trust_env=False)
        owns_client = True

    try:
        remaining = timeout_s
        if deadline is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise DestiladorError(
                    ErrorCode.SERVICE_UNAVAILABLE,
                    "Tempo limite excedido ao buscar recurso remoto.",
                    status_code=504,
                    retryable=True,
                )

        try:
            async with active_client.stream(
                "GET",
                request_url,
                headers=headers_out,
                extensions=extensions,
                timeout=remaining,
            ) as response:
                headers = {k.lower(): v for k, v in response.headers.items()}
                if response.status_code in _REDIRECT_STATUS_CODES:
                    return response.status_code, headers, b""

                buffer = bytearray()
                total = 0
                async for chunk in response.aiter_bytes():
                    if deadline is not None and time.monotonic() > deadline:
                        raise DestiladorError(
                            ErrorCode.SERVICE_UNAVAILABLE,
                            "Tempo limite excedido ao baixar recurso remoto.",
                            status_code=504,
                            retryable=True,
                        )
                    total += len(chunk)
                    if total > max_bytes:
                        raise DestiladorError(
                            ErrorCode.PAYLOAD_TOO_LARGE,
                            f"Resposta excede o limite máximo de {max_bytes} bytes.",
                            status_code=413,
                        )
                    buffer.extend(chunk)
                return response.status_code, headers, bytes(buffer)
        except httpx.TimeoutException as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Tempo limite excedido ao buscar recurso remoto.",
                status_code=504,
                retryable=True,
            ) from exc
        except httpx.HTTPError as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                f"Falha de rede ao buscar recurso remoto: {exc}",
                status_code=503,
                retryable=True,
            ) from exc
    finally:
        if owns_client:
            await active_client.aclose()


async def safe_fetch_with_redirects_async(
    url: str,
    *,
    async_fetcher: AsyncFetcherFn | None = None,
    resolver: ResolverFn | None = None,
    max_redirects: int = 3,
    max_bytes: int = 5 * 1024 * 1024,
    timeout_s: float = 10.0,
    client: httpx.AsyncClient | None = None,
    pool: PinnedAsyncHttpPool | None = None,
) -> tuple[str, bytes, dict[str, str]]:
    """Executa GET assíncrono seguro com orçamento único de timeout entre redirects."""
    deadline = time.monotonic() + max(0.01, float(timeout_s))
    current_url, resolved_ips = await asyncio.to_thread(
        _resolve_and_validate_url, url, resolver=resolver
    )
    redirects = 0

    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Tempo limite excedido ao buscar recurso remoto.",
                status_code=504,
                retryable=True,
            )

        if async_fetcher is not None:
            try:
                status_code, raw_headers, body = await asyncio.wait_for(
                    async_fetcher(current_url, remaining, max_bytes),
                    timeout=remaining,
                )
            except TimeoutError as exc:
                raise DestiladorError(
                    ErrorCode.SERVICE_UNAVAILABLE,
                    "Tempo limite excedido ao buscar recurso remoto.",
                    status_code=504,
                    retryable=True,
                ) from exc
        else:
            status_code, raw_headers, body = await _default_async_fetcher(
                current_url,
                remaining,
                max_bytes,
                pinned_ip=resolved_ips[0] if resolved_ips else None,
                client=client,
                pool=pool,
                deadline=deadline,
            )

        headers = {str(k).lower(): str(v) for k, v in (raw_headers or {}).items()}
        if status_code in _REDIRECT_STATUS_CODES:
            current_url, resolved_ips = await asyncio.to_thread(
                _resolve_next_redirect,
                current_url,
                headers,
                redirects,
                max_redirects,
                resolver,
            )
            redirects += 1
            continue

        _raise_for_http_error(status_code)

        if len(body) > max_bytes:
            raise DestiladorError(
                ErrorCode.PAYLOAD_TOO_LARGE,
                f"Resposta excede o limite máximo de {max_bytes} bytes.",
                status_code=413,
            )

        return current_url, body, headers


def safe_stream_to_tempfile(
    url: str,
    fetcher: FetcherFn | None = None,
    resolver: ResolverFn | None = None,
    max_redirects: int = 3,
    max_bytes: int = 5 * 1024 * 1024,
    timeout_s: float = 60.0,
    temp_dir: Path | None = None,
    head_bytes: int = 512,
    heartbeat_cb: Callable[[], Any] | None = None,
    heartbeat_interval_s: float = 5.0,
) -> tuple[str, Path, str, int, bytes, dict[str, str]]:
    """Executa GET seguro em streaming para arquivo temporário (O(1) RAM).

    Valida DNS/IP na URL inicial e em cada redirect com IP fixado e SNI.
    Retorna `(final_url, temp_path, sha256_hex, total_bytes, head_sample, headers)`.
    """
    current_url, resolved_ips = _resolve_and_validate_url(url, resolver=resolver)
    redirects = 0

    while True:
        effective_fetcher = fetcher
        if effective_fetcher is None and _default_fetcher is not _ORIG_DEFAULT_FETCHER:
            pinned = resolved_ips[0] if resolved_ips else None

            def _patched_fetcher(u: str, t: float, m: int, _p: str | None = pinned) -> Any:
                return _default_fetcher(u, t, m, pinned_ip=_p)

            effective_fetcher = _patched_fetcher

        if effective_fetcher is not None:
            status_code, raw_headers, body = effective_fetcher(current_url, timeout_s, max_bytes)
            headers = {str(k).lower(): str(v) for k, v in (raw_headers or {}).items()}
            if status_code in _REDIRECT_STATUS_CODES:
                current_url, resolved_ips = _resolve_next_redirect(
                    current_url, headers, redirects, max_redirects, resolver
                )
                redirects += 1
                continue

            _raise_for_http_error(status_code)
            if len(body) > max_bytes:
                raise DestiladorError(
                    ErrorCode.PAYLOAD_TOO_LARGE,
                    f"Resposta excede o limite máximo de {max_bytes} bytes.",
                    status_code=413,
                )
            tmp_path: Path | None = None
            try:
                if temp_dir is not None:
                    Path(temp_dir).mkdir(parents=True, exist_ok=True)
                with tempfile.NamedTemporaryFile(dir=temp_dir, delete=False) as fh:
                    tmp_path = Path(fh.name)
                    fh.write(body)
                    fh.flush()
                    os.fsync(fh.fileno())
                digest = hashlib.sha256(body).hexdigest()
                return current_url, tmp_path, digest, len(body), body[:head_bytes], headers
            except Exception:
                if tmp_path is not None and tmp_path.exists():
                    tmp_path.unlink(missing_ok=True)
                raise

        pinned_ip = resolved_ips[0] if resolved_ips else None
        request_url, headers_out, extensions = _build_pinned_request(current_url, pinned_ip)

        tmp_path = None
        try:
            with httpx.Client(follow_redirects=False, timeout=timeout_s, trust_env=False) as client:
                with client.stream(
                    "GET", request_url, headers=headers_out, extensions=extensions
                ) as response:
                    headers = {k.lower(): v for k, v in response.headers.items()}
                    if response.status_code in _REDIRECT_STATUS_CODES:
                        current_url, resolved_ips = _resolve_next_redirect(
                            current_url, headers, redirects, max_redirects, resolver
                        )
                        redirects += 1
                        continue

                    _raise_for_http_error(response.status_code)

                    if temp_dir is not None:
                        Path(temp_dir).mkdir(parents=True, exist_ok=True)
                    hasher = hashlib.sha256()
                    head = bytearray()
                    total = 0
                    last_hb = time.monotonic()

                    with tempfile.NamedTemporaryFile(dir=temp_dir, delete=False) as fh:
                        tmp_path = Path(fh.name)
                        for chunk in response.iter_bytes():
                            if not chunk:
                                continue
                            total += len(chunk)
                            if total > max_bytes:
                                raise DestiladorError(
                                    ErrorCode.PAYLOAD_TOO_LARGE,
                                    f"Resposta excede o limite máximo de {max_bytes} bytes.",
                                    status_code=413,
                                )
                            if len(head) < head_bytes:
                                head.extend(chunk[: head_bytes - len(head)])
                            hasher.update(chunk)
                            fh.write(chunk)
                            if heartbeat_cb is not None:
                                now = time.monotonic()
                                if now - last_hb >= heartbeat_interval_s:
                                    heartbeat_cb()
                                    last_hb = now
                        fh.flush()
                        os.fsync(fh.fileno())

                    assert tmp_path is not None
                    return current_url, tmp_path, hasher.hexdigest(), total, bytes(head), headers
        except Exception:
            if tmp_path is not None and tmp_path.exists():
                tmp_path.unlink(missing_ok=True)
            raise


class SupportedUrlAdapter:
    """Allowlist de adaptadores autorizados para mídia direta e feeds RSS/Atom."""

    def __init__(
        self,
        allowed_hosts: set[str] | None = None,
        resolver: ResolverFn | None = None,
    ) -> None:
        self.allowed_hosts = (
            {h.lower().strip().rstrip(".") for h in allowed_hosts if h.strip()}
            if allowed_hosts
            else set()
        )
        self.resolver = resolver

    def classify_and_validate(self, url: str, kind: str = "url") -> str:
        """Valida URL contra SSRF primeiro e depois verifica allowlist do adaptador."""
        normalized_url = validate_safe_public_url(url, resolver=self.resolver)
        parsed = urlsplit(normalized_url)
        hostname = (parsed.hostname or "").lower().rstrip(".")
        path_lower = parsed.path.lower()
        normalized_kind = kind.strip().lower()

        if normalized_kind == "youtube":
            from packages.providers.youtube_captions import normalize_youtube_url

            canonical_watch_url, _ = normalize_youtube_url(normalized_url)
            return canonical_watch_url

        if hostname in self.allowed_hosts:
            return normalized_url

        if normalized_kind == "article":
            return normalized_url

        if normalized_kind == "rss":
            if (
                any(path_lower.endswith(ext) for ext in ALLOWED_RSS_SUFFIXES)
                or _RSS_PATH_HINT_RE.search(path_lower) is not None
            ):
                return normalized_url
            raise DestiladorError(
                ErrorCode.SOURCE_UNSUPPORTED,
                SUPPORTED_UNSUPPORTED_MESSAGE,
                status_code=422,
            )

        if any(path_lower.endswith(ext) for ext in ALLOWED_MEDIA_SUFFIXES):
            return normalized_url

        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            SUPPORTED_UNSUPPORTED_MESSAGE,
            status_code=422,
        )


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.split("}", 1)[1].lower()
    return tag.lower()


def _child_text(element: ET.Element, *names: str) -> str | None:
    targets = {n.lower() for n in names}
    for child in element:
        if _local_tag(child.tag) in targets and child.text:
            text = child.text.strip()
            if text:
                return text
    return None


def _parse_duration_ms(raw: str | None) -> int | None:
    if not raw:
        return None
    cleaned = raw.strip()
    if not cleaned:
        return None
    if cleaned.isdigit():
        return int(cleaned) * 1000
    parts = cleaned.split(":")
    if not all(p.isdigit() for p in parts):
        return None
    if len(parts) == 2:
        minutes, seconds = int(parts[0]), int(parts[1])
        return (minutes * 60 + seconds) * 1000
    if len(parts) == 3:
        hours, minutes, seconds = int(parts[0]), int(parts[1]), int(parts[2])
        return (hours * 3600 + minutes * 60 + seconds) * 1000
    return None


def parse_rss_enclosures(
    xml_bytes: bytes,
    resolver: ResolverFn | None = None,
    max_episodes: int | None = None,
) -> list[dict[str, Any]]:
    """Extrai episódios RSS/Atom com enclosures validados contra SSRF e XXE."""
    if not xml_bytes or not xml_bytes.strip():
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Feed XML vazio.",
            status_code=422,
        )

    if _XXE_PATTERN.search(xml_bytes):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Feed XML contém DOCTYPE/ENTITY não permitido (proteção XXE).",
            status_code=422,
        )

    try:
        decoded = xml_bytes.decode("utf-8-sig")
    except UnicodeDecodeError:
        try:
            decoded = xml_bytes.decode("utf-16")
        except UnicodeDecodeError as exc:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Feed XML deve estar codificado em UTF-8 válido.",
                status_code=422,
            ) from exc

    if _XXE_TEXT_PATTERN.search(decoded):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Feed XML contém DOCTYPE/ENTITY não permitido (proteção XXE).",
            status_code=422,
        )

    try:
        root = ET.fromstring(decoded)
    except ET.ParseError as exc:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Feed RSS/Atom malformado.",
            status_code=422,
        ) from exc

    cached_resolver = make_cached_resolver(resolver)
    episodes: list[dict[str, Any]] = []

    for elem in root.iter():
        if max_episodes is not None and len(episodes) >= max_episodes:
            break
        tag = _local_tag(elem.tag)
        if tag == "item":
            enclosure = None
            for child in elem:
                if _local_tag(child.tag) == "enclosure":
                    enclosure = child
                    break
            if enclosure is None:
                continue
            raw_url = enclosure.attrib.get("url", "").strip()
            if not raw_url:
                continue
            safe_url = validate_safe_public_url(raw_url, resolver=cached_resolver)
            episodes.append(
                {
                    "title": _child_text(elem, "title") or "Episódio sem título",
                    "enclosure_url": safe_url,
                    "mime_type": enclosure.attrib.get("type", "").strip() or None,
                    "duration_ms": _parse_duration_ms(_child_text(elem, "duration")),
                    "guid": _child_text(elem, "guid"),
                }
            )
        elif tag == "entry":
            enclosure_link = None
            for child in elem:
                if (
                    _local_tag(child.tag) == "link"
                    and child.attrib.get("rel", "").lower() == "enclosure"
                ):
                    enclosure_link = child
                    break
            if enclosure_link is None:
                continue
            raw_url = enclosure_link.attrib.get("href", "").strip()
            if not raw_url:
                continue
            safe_url = validate_safe_public_url(raw_url, resolver=cached_resolver)
            episodes.append(
                {
                    "title": _child_text(elem, "title") or "Episódio sem título",
                    "enclosure_url": safe_url,
                    "mime_type": enclosure_link.attrib.get("type", "").strip() or None,
                    "duration_ms": _parse_duration_ms(_child_text(elem, "duration")),
                    "guid": _child_text(elem, "id"),
                }
            )

    return episodes
