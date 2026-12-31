"""Aplicação FastAPI v1 do Destilador (F1 / PR-02)."""

from __future__ import annotations

import hmac
import importlib.util
import re
import shutil
import sqlite3
import threading
import time
from collections import deque
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from uuid import uuid4

from fastapi import Depends, FastAPI, Query, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field
from starlette.exceptions import HTTPException as StarletteHTTPException

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.lenses import validate_custom_lens_instructions
from packages.domain.models import (
    BackupOut,
    CollectionOut,
    ErrorDetail,
    ErrorEnvelope,
    LensDeleteOut,
    LensOut,
    LensUpdateIn,
    NoteCreate,
    NoteOut,
    PairingCodeOut,
    PairingExchangeIn,
    SessionOut,
    SettingsOut,
    SettingsPatch,
    SourceOut,
    TagOut,
)
from packages.domain.version import API_VERSION, APP_VERSION
from packages.storage.blobs import BlobStore
from packages.storage.search import purge_deleted_source
from services.api.config import ApiConfig
from services.api.logging_utils import get_api_logger, is_sensitive_key, redact_text
from services.api.routes_highlights import create_highlights_router
from services.api.routes_ingest import create_ingest_router
from services.api.routes_insights import create_insights_router
from services.api.routes_jobs import create_jobs_router
from services.api.routes_qa_export import create_qa_export_router
from services.api.routes_search import create_search_router
from services.api.routes_sources_url import create_sources_url_router

logger = get_api_logger("destilador.api")

_SAFE_BACKUP_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
_SAFE_REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
_PUBLIC_PATHS = frozenset(
    {
        f"/{API_VERSION}/health",
        f"/{API_VERSION}/auth/pairing/exchange",
        f"/{API_VERSION}/openapi.json",
        f"/{API_VERSION}/docs",
        "/openapi.json",
        "/docs",
        "/redoc",
    }
)
_QUERY_TOKEN_KEYS = frozenset(
    {"token", "access_token", "refresh_token", "api_key", "apikey", "bearer", "authorization"}
)
_PAIRING_MAX_FAILURES_PER_IP = 5
_PAIRING_MAX_FAILURES_GLOBAL = 20
_PAIRING_WINDOW_SECONDS = 60.0


class _PairingRateLimiter:
    """Rate limiter thread-safe em memória para tentativas falhas de pareamento."""

    def __init__(
        self,
        max_per_ip: int = _PAIRING_MAX_FAILURES_PER_IP,
        max_global: int = _PAIRING_MAX_FAILURES_GLOBAL,
        window_seconds: float = _PAIRING_WINDOW_SECONDS,
    ) -> None:
        self._max_per_ip = max_per_ip
        self._max_global = max_global
        self._window_seconds = window_seconds
        self._lock = threading.Lock()
        self._by_ip: dict[str, deque[float]] = {}
        self._global: deque[float] = deque()

    def _prune(self, bucket: deque[float], cutoff: float) -> None:
        while bucket and bucket[0] <= cutoff:
            bucket.popleft()

    def check(self, client_ip: str) -> None:
        now = time.monotonic()
        cutoff = now - self._window_seconds
        with self._lock:
            self._prune(self._global, cutoff)
            ip_bucket = self._by_ip.get(client_ip)
            if ip_bucket is not None:
                self._prune(ip_bucket, cutoff)
                if not ip_bucket:
                    self._by_ip.pop(client_ip, None)
                    ip_bucket = None
            if (ip_bucket is not None and len(ip_bucket) >= self._max_per_ip) or len(
                self._global
            ) >= self._max_global:
                raise DestiladorError(
                    ErrorCode.RATE_LIMITED,
                    "Muitas tentativas de pareamento. Aguarde antes de tentar novamente.",
                    status_code=429,
                    retryable=True,
                )

    def record_failure(self, client_ip: str) -> None:
        now = time.monotonic()
        cutoff = now - self._window_seconds
        with self._lock:
            self._prune(self._global, cutoff)
            self._global.append(now)
            ip_bucket = self._by_ip.setdefault(client_ip, deque())
            self._prune(ip_bucket, cutoff)
            ip_bucket.append(now)


class SessionCreateIn(BaseModel):
    """Payload de emissão de sessão local."""

    model_config = ConfigDict(extra="forbid")

    label: str = Field(min_length=1, max_length=120)
    ttl_seconds: int = Field(default=86400, ge=60, le=30 * 86400)


class SessionCreatedOut(SessionOut):
    """Resposta única de criação de sessão contendo o token Bearer."""

    token: str


class SessionRevokedOut(BaseModel):
    """Resposta de revogação de sessão."""

    id: str
    revoked: bool = True


class PairingCodeCreateIn(BaseModel):
    """Payload opcional para emissão de código de pareamento."""

    model_config = ConfigDict(extra="forbid")

    ttl_seconds: int = Field(default=300, ge=30, le=900)


class LensCreateIn(BaseModel):
    """Payload de criação de lente personalizada."""

    model_config = ConfigDict(extra="forbid")

    key: str = Field(min_length=2, max_length=64, pattern=r"^[a-z0-9][a-z0-9_-]*$")
    title: str = Field(min_length=1, max_length=120)
    description: str = Field(min_length=1, max_length=500)
    prompt: str = Field(min_length=1, max_length=20_000)
    output_schema_version: str = Field(default="1.0", min_length=1, max_length=16)


class SourceListOut(BaseModel):
    """Resposta paginada de fontes."""

    items: list[SourceOut]
    next_cursor: str | None = None


class SourceDeleteOut(BaseModel):
    """Resposta assíncrona de exclusão lógica de fonte."""

    id: str
    status: str = "deletion_queued"


class NoteDeleteOut(BaseModel):
    """Resposta de exclusão de nota."""

    id: str
    deleted: bool = True


class CollectionCreateIn(BaseModel):
    """Payload de criação de coleção salva."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=120)
    description: str = Field(default="", max_length=500)


class CollectionUpdateIn(BaseModel):
    """Payload de renomeação/atualização de coleção salva."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=120)
    description: str | None = Field(default=None, max_length=500)


class CollectionDeleteOut(BaseModel):
    """Resposta de exclusão de coleção."""

    id: str
    deleted: bool = True


class TagCreateIn(BaseModel):
    """Payload de criação de tag leve."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=80)


class TagUpdateIn(BaseModel):
    """Payload de renomeação de tag leve."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=80)


class TagDeleteOut(BaseModel):
    """Resposta de exclusão de tag."""

    id: str
    deleted: bool = True


class BulkSourceLinksIn(BaseModel):
    """Payload para vincular ou desvincular fontes em lote."""

    model_config = ConfigDict(extra="forbid")

    source_ids: list[str] = Field(min_length=1, max_length=500)


class CollectionSourcesMutateOut(BaseModel):
    """Resposta de vinculação/desvinculação em lote em uma coleção."""

    collection_id: str
    added: int | None = None
    removed: int | None = None
    source_ids: list[str] = Field(default_factory=list)
    source_count: int = 0


class TagSourcesMutateOut(BaseModel):
    """Resposta de vinculação/desvinculação em lote em uma tag."""

    tag_id: str
    added: int | None = None
    removed: int | None = None
    source_ids: list[str] = Field(default_factory=list)
    source_count: int = 0


class BackupRestoreIn(BaseModel):
    """Payload de restauração segura em staging."""

    model_config = ConfigDict(extra="forbid")

    filename: str = Field(min_length=1, max_length=128)
    expected_sha256: str | None = Field(default=None, min_length=64, max_length=64)


class BackupRestoreOut(BaseModel):
    """Resumo público de restauração sem caminhos absolutos."""

    status: str
    filename: str
    integrity_check: str | None = None
    sha256: str | None = None


@dataclass
class ApiRuntime:
    """Dependências inicializadas da API (SQLite + repositórios)."""

    config: ApiConfig
    db: Any
    sessions: Any
    settings: Any
    lenses: Any
    sources: Any
    notes: Any
    collections: Any
    tags: Any


def _build_runtime(config: ApiConfig) -> ApiRuntime:
    from packages.storage.db import Database
    from packages.storage.repositories import (
        CollectionRepository,
        LensRepository,
        NoteRepository,
        SessionRepository,
        SettingsRepository,
        SourceRepository,
        TagRepository,
    )

    config.data_dir.mkdir(parents=True, exist_ok=True)
    config.backups_dir.mkdir(parents=True, exist_ok=True)

    db = Database(config.db_path)
    db.migrate()

    lenses = LensRepository(db)
    lenses.seed_default_lenses()

    return ApiRuntime(
        config=config,
        db=db,
        sessions=SessionRepository(db),
        settings=SettingsRepository(db),
        lenses=lenses,
        sources=SourceRepository(db),
        notes=NoteRepository(db),
        collections=CollectionRepository(db),
        tags=TagRepository(db),
    )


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


def _request_id(request: Request) -> str:
    return getattr(request.state, "request_id", "req_unknown")


def _error_response(
    *,
    code: ErrorCode,
    message: str,
    status_code: int,
    retryable: bool,
    request_id: str,
) -> JSONResponse:
    envelope = ErrorEnvelope(
        error=ErrorDetail(
            code=code,
            message=message,
            retryable=retryable,
            request_id=request_id,
        )
    )
    return JSONResponse(
        status_code=status_code,
        content=envelope.model_dump(mode="json"),
        headers={"X-Request-Id": request_id},
    )


def _validate_safe_backup_filename(filename: str) -> str:
    if (
        not filename
        or ".." in filename
        or "/" in filename
        or "\\" in filename
        or ":" in filename
        or not _SAFE_BACKUP_NAME_RE.match(filename)
    ):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "Nome de arquivo de backup inválido.",
            status_code=400,
        )
    return filename


def _as_dict(value: Any) -> dict[str, Any]:
    if isinstance(value, BaseModel):
        return value.model_dump(mode="json")
    if isinstance(value, dict):
        return dict(value)
    return dict(value.__dict__)


def _strip_absolute_paths(payload: dict[str, Any]) -> dict[str, Any]:
    """Remove campos que contenham caminhos absolutos do servidor."""
    blocked_keys = {"path", "backup_path", "file_path", "db_path", "absolute_path", "staging_dir"}
    cleaned: dict[str, Any] = {}
    for key, value in payload.items():
        if key.lower() in blocked_keys:
            continue
        if isinstance(value, Path):
            cleaned[key] = value.name
        else:
            cleaned[key] = value
    return cleaned


def _parse_bearer_token(header_value: str | None) -> str:
    if not header_value:
        raise DestiladorError(
            ErrorCode.UNAUTHORIZED,
            "Autenticação obrigatória.",
            status_code=401,
        )
    parts = header_value.strip().split(" ", 1)
    if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1].strip():
        raise DestiladorError(
            ErrorCode.UNAUTHORIZED,
            "Formato de header Authorization inválido.",
            status_code=401,
        )
    return parts[1].strip()


def _extract_source_list(result: Any) -> tuple[list[dict[str, Any]], str | None]:
    if isinstance(result, tuple) and len(result) == 2:
        items, cursor = result
        return [_as_dict(item) for item in items], cursor
    if isinstance(result, dict):
        items = result.get("items", [])
        cursor = result.get("next_cursor")
        return [_as_dict(item) for item in items], cursor
    return [_as_dict(item) for item in result], None


def _sanitize_session_item(raw: Any) -> dict[str, Any]:
    data = _as_dict(raw)
    data.pop("token", None)
    data.pop("token_hash", None)
    return data


def _build_backup_response(raw: Any) -> dict[str, Any]:
    data = _strip_absolute_paths(_as_dict(raw))
    if "filename" not in data:
        for alt in ("file_name", "name", "backup_name"):
            if alt in data:
                data["filename"] = str(data[alt])
                break
    if "filename" in data:
        data["filename"] = Path(str(data["filename"])).name
    if "db_sha256" not in data and "sha256" in data:
        data["db_sha256"] = data["sha256"]
    if "bytes" not in data and "size_bytes" in data:
        data["bytes"] = data["size_bytes"]
    return data


def create_app(
    data_dir: Path | None = None,
    bootstrap_token: str | None = None,
) -> FastAPI:
    """Cria a instância FastAPI do Destilador."""
    config = ApiConfig.from_env(data_dir=data_dir, bootstrap_token=bootstrap_token)

    application = FastAPI(
        title="Destilador API",
        version=APP_VERSION,
        docs_url=f"/{API_VERSION}/docs",
        openapi_url=f"/{API_VERSION}/openapi.json",
    )
    application.state.config = config
    application.state.runtime = _build_runtime(config) if data_dir is not None else None
    pairing_limiter = _PairingRateLimiter()
    upload_paths = frozenset(
        {
            f"/{API_VERSION}/sources/upload",
            f"/{API_VERSION}/sources/upload/batch",
        }
    )

    def get_runtime() -> ApiRuntime:
        runtime: ApiRuntime | None = application.state.runtime
        if runtime is None:
            runtime = _build_runtime(application.state.config)
            application.state.runtime = runtime
        return runtime

    def require_auth(request: Request) -> dict[str, Any]:
        for param_key in request.query_params:
            if param_key.lower() in _QUERY_TOKEN_KEYS or is_sensitive_key(param_key):
                raise DestiladorError(
                    ErrorCode.UNAUTHORIZED,
                    "Token em query string não é permitido.",
                    status_code=401,
                )

        token = _parse_bearer_token(request.headers.get("authorization"))
        runtime = get_runtime()

        cfg_bootstrap = runtime.config.bootstrap_token
        if cfg_bootstrap and hmac.compare_digest(
            token.encode("utf-8"), cfg_bootstrap.encode("utf-8")
        ):
            return {"id": "bootstrap", "label": "bootstrap", "bootstrap": True}

        session = runtime.sessions.verify_token(token)
        if not session:
            raise DestiladorError(
                ErrorCode.UNAUTHORIZED,
                "Token inválido, expirado ou revogado.",
                status_code=401,
            )
        return _as_dict(session)

    auth_dep = Depends(require_auth)

    @application.middleware("http")
    async def request_context_middleware(
        request: Request,
        call_next: Callable[[Request], Awaitable[Response]],
    ) -> Response:
        incoming_id = request.headers.get("x-request-id", "").strip()
        req_id = (
            incoming_id if _SAFE_REQUEST_ID_RE.match(incoming_id) else f"req_{uuid4().hex[:16]}"
        )
        request.state.request_id = req_id

        start = time.perf_counter()
        safe_path = redact_text(request.url.path)

        if request.method == "POST" and request.url.path in upload_paths:
            try:
                require_auth(request)
            except DestiladorError as exc:
                duration_ms = round((time.perf_counter() - start) * 1000, 2)
                logger.info(
                    "HTTP request",
                    extra={
                        "request_id": req_id,
                        "method": request.method,
                        "path": safe_path,
                        "status_code": exc.status_code,
                        "duration_ms": duration_ms,
                    },
                )
                return _error_response(
                    code=exc.code,
                    message=exc.message,
                    status_code=exc.status_code,
                    retryable=exc.retryable,
                    request_id=req_id,
                )

        try:
            response = await call_next(request)
        except Exception:
            duration_ms = round((time.perf_counter() - start) * 1000, 2)
            logger.error(
                "Unhandled request error",
                extra={
                    "request_id": req_id,
                    "method": request.method,
                    "path": safe_path,
                    "status_code": 500,
                    "duration_ms": duration_ms,
                },
            )
            return _error_response(
                code=ErrorCode.INTERNAL_ERROR,
                message="Erro interno do servidor.",
                status_code=500,
                retryable=False,
                request_id=req_id,
            )

        response.headers["X-Request-Id"] = req_id
        duration_ms = round((time.perf_counter() - start) * 1000, 2)
        logger.info(
            "HTTP request",
            extra={
                "request_id": req_id,
                "method": request.method,
                "path": safe_path,
                "status_code": response.status_code,
                "duration_ms": duration_ms,
            },
        )
        return response

    @application.exception_handler(DestiladorError)
    async def handle_destilador_error(request: Request, exc: DestiladorError) -> JSONResponse:
        req_id = _request_id(request)
        if exc.alternatives:
            return JSONResponse(
                status_code=exc.status_code,
                content={
                    "error": {
                        "code": exc.code,
                        "message": exc.message,
                        "retryable": exc.retryable,
                        "request_id": req_id,
                    },
                    "alternatives": exc.alternatives,
                },
                headers={"X-Request-Id": req_id},
            )
        return _error_response(
            code=exc.code,
            message=exc.message,
            status_code=exc.status_code,
            retryable=exc.retryable,
            request_id=req_id,
        )

    @application.exception_handler(RequestValidationError)
    async def handle_validation_error(
        request: Request, exc: RequestValidationError
    ) -> JSONResponse:
        details: list[str] = []
        for err in exc.errors():
            loc = ".".join(str(part) for part in err.get("loc", ()) if part != "body")
            msg = str(err.get("msg", "valor inválido"))
            details.append(f"{loc}: {msg}" if loc else msg)
        summary = "; ".join(details) if details else "Dados de entrada inválidos."
        return _error_response(
            code=ErrorCode.SCHEMA_INVALID,
            message=redact_text(summary),
            status_code=422,
            retryable=False,
            request_id=_request_id(request),
        )

    @application.exception_handler(StarletteHTTPException)
    async def handle_http_exception(request: Request, exc: StarletteHTTPException) -> JSONResponse:
        status_code = exc.status_code
        code_map = {
            400: ErrorCode.VALIDATION_ERROR,
            401: ErrorCode.UNAUTHORIZED,
            403: ErrorCode.FORBIDDEN,
            404: ErrorCode.NOT_FOUND,
            409: ErrorCode.CONFLICT,
            413: ErrorCode.PAYLOAD_TOO_LARGE,
            422: ErrorCode.SCHEMA_INVALID,
            429: ErrorCode.RATE_LIMITED,
            503: ErrorCode.SERVICE_UNAVAILABLE,
        }
        code = code_map.get(status_code, ErrorCode.INTERNAL_ERROR)
        message = (
            redact_text(str(exc.detail))
            if exc.detail and status_code < 500
            else "Erro ao processar requisição."
        )
        return _error_response(
            code=code,
            message=message,
            status_code=status_code,
            retryable=status_code in {429, 503},
            request_id=_request_id(request),
        )

    @application.exception_handler(Exception)
    async def handle_unexpected_error(request: Request, exc: Exception) -> JSONResponse:
        logger.error(
            "Unhandled exception: %s",
            type(exc).__name__,
            extra={"request_id": _request_id(request)},
        )
        return _error_response(
            code=ErrorCode.INTERNAL_ERROR,
            message="Erro interno do servidor.",
            status_code=500,
            retryable=False,
            request_id=_request_id(request),
        )

    # ---- Compatibilidade OpenAPI em /openapi.json ----
    @application.get("/openapi.json", include_in_schema=False)
    def root_openapi() -> dict[str, Any]:
        return application.openapi()

    # ---- Health (público local) ----
    @application.get(f"/{API_VERSION}/health")
    def health() -> dict[str, Any]:
        return build_health_payload()

    # ---- Sessões locais ----
    @application.post(
        f"/{API_VERSION}/auth/sessions",
        response_model=SessionCreatedOut,
        status_code=201,
    )
    def create_session(
        payload: SessionCreateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        created = runtime.sessions.create_session(
            label=payload.label,
            ttl_seconds=payload.ttl_seconds,
        )
        return _as_dict(created)

    @application.get(
        f"/{API_VERSION}/auth/sessions",
        response_model=list[SessionOut],
    )
    def list_sessions(
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        return [_sanitize_session_item(item) for item in runtime.sessions.list_sessions()]

    @application.delete(
        f"/{API_VERSION}/auth/sessions/{{session_id}}",
        response_model=SessionRevokedOut,
    )
    def revoke_session(
        session_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        revoked = runtime.sessions.revoke_session(session_id)
        if revoked is False:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Sessão não encontrada.",
                status_code=404,
            )
        return {"id": session_id, "revoked": True}

    # ---- Pareamento Android ----
    @application.post(
        f"/{API_VERSION}/auth/pairing/code",
        response_model=PairingCodeOut,
        status_code=201,
    )
    def create_pairing_code(
        payload: PairingCodeCreateIn | None = None,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        ttl_seconds = payload.ttl_seconds if payload is not None else 300
        created = runtime.sessions.create_pairing_code(ttl_seconds=ttl_seconds)
        return _as_dict(created)

    @application.post(
        f"/{API_VERSION}/auth/pairing/exchange",
        response_model=SessionCreatedOut,
        status_code=201,
    )
    def exchange_pairing_code(
        payload: PairingExchangeIn,
        request: Request,
    ) -> dict[str, Any]:
        client_ip = request.client.host if request.client else "unknown"
        pairing_limiter.check(client_ip)
        runtime = get_runtime()
        created = runtime.sessions.exchange_pairing_code(
            code=payload.code,
            device_name=payload.device_name,
        )
        if not created:
            pairing_limiter.record_failure(client_ip)
            raise DestiladorError(
                ErrorCode.UNAUTHORIZED,
                "Código de pareamento inválido, expirado ou já utilizado.",
                status_code=401,
            )
        return _as_dict(created)

    # ---- Settings (somente não secretas) ----
    @application.get(
        f"/{API_VERSION}/settings",
        response_model=SettingsOut,
    )
    def get_settings(
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.settings.get_settings())

    @application.patch(
        f"/{API_VERSION}/settings",
        response_model=SettingsOut,
    )
    def patch_settings(
        payload: SettingsPatch,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        updates = payload.model_dump(exclude_none=True)
        for key in updates:
            if is_sensitive_key(key):
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    f"Chave secreta não permitida em settings: {key}.",
                    status_code=422,
                )
        runtime = get_runtime()
        current_settings = runtime.settings.get_settings()
        effective_remote_enabled = bool(
            updates.get("remote_enabled", current_settings.get("remote_enabled", False))
        )
        from packages.providers.provider_resolver import (
            REMOTE_MODEL_PROFILES,
            normalize_model_profile,
        )

        if "provider_profile" in updates:
            target_profile = normalize_model_profile(str(updates["provider_profile"]))
            if target_profile in REMOTE_MODEL_PROFILES and not effective_remote_enabled:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    (
                        "Para definir um provedor remoto como padrão, ative primeiro "
                        "'Permitir provedores remotos'."
                    ),
                    status_code=422,
                )
        elif updates.get("remote_enabled") is False:
            current_profile = normalize_model_profile(
                str(current_settings.get("provider_profile", "local_ollama"))
            )
            if current_profile in REMOTE_MODEL_PROFILES:
                updates["provider_profile"] = "local_ollama"

        updated = runtime.settings.patch_settings(updates)
        return _as_dict(updated)

    # ---- Lentes ----
    @application.get(
        f"/{API_VERSION}/lenses",
        response_model=list[LensOut],
    )
    def list_lenses(
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        return [_as_dict(item) for item in runtime.lenses.list_lenses()]

    @application.post(
        f"/{API_VERSION}/lenses",
        response_model=LensOut,
        status_code=201,
    )
    def create_lens(
        payload: LensCreateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        try:
            validated_prompt = validate_custom_lens_instructions(payload.prompt)
        except DestiladorError as exc:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                exc.message,
                status_code=422,
            ) from exc
        runtime = get_runtime()
        created = runtime.lenses.create_custom_lens(
            key=payload.key,
            title=payload.title,
            description=payload.description,
            prompt=validated_prompt,
            output_schema_version=payload.output_schema_version,
        )
        return _as_dict(created)

    @application.patch(
        f"/{API_VERSION}/lenses/{{lens_id}}",
        response_model=LensOut,
    )
    def update_lens(
        lens_id: str,
        payload: LensUpdateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        title = payload.title.strip()
        description = payload.description.strip()
        if not title or not description:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Título e descrição da lente não podem ficar vazios.",
                status_code=422,
            )
        try:
            validated_prompt = validate_custom_lens_instructions(payload.prompt)
        except DestiladorError as exc:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                exc.message,
                status_code=422,
            ) from exc
        runtime = get_runtime()
        updated = runtime.lenses.update_custom_lens(
            lens_id,
            title=title,
            description=description,
            prompt=validated_prompt,
        )
        return _as_dict(updated)

    @application.delete(
        f"/{API_VERSION}/lenses/{{lens_id}}",
        response_model=LensDeleteOut,
    )
    def delete_lens(
        lens_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.lenses.delete_custom_lens(lens_id))

    # ---- Fontes ----
    @application.get(
        f"/{API_VERSION}/sources",
        response_model=SourceListOut,
    )
    def list_sources(
        limit: int = Query(default=20, ge=1, le=100),
        cursor: str | None = Query(default=None),
        status: str | None = Query(default=None),
        q: str | None = Query(default=None),
        language: str | None = Query(default=None),
        lens: str | None = Query(default=None),
        collection_id: str | None = Query(default=None),
        tag: str | None = Query(default=None),
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        raw = runtime.sources.list_sources(
            limit=limit,
            cursor=cursor,
            status=status,
            q=q,
            language=language,
            lens=lens,
            collection_id=collection_id,
            tag=tag,
        )
        items, next_cursor = _extract_source_list(raw)
        return {"items": items, "next_cursor": next_cursor}

    @application.get(
        f"/{API_VERSION}/sources/{{source_id}}",
        response_model=SourceOut,
    )
    def get_source(
        source_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        source = runtime.sources.get_source(source_id)
        if not source:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )
        return _as_dict(source)

    @application.delete(
        f"/{API_VERSION}/sources/{{source_id}}",
        response_model=SourceDeleteOut,
        status_code=202,
    )
    def delete_source(
        source_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        source = runtime.sources.get_source(source_id)
        if not source:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )
        purge_deleted_source(
            runtime.db,
            BlobStore(runtime.config.data_dir / "blobs"),
            source_id,
            exports_dir=runtime.config.data_dir / "exports",
        )
        return {"id": source_id, "status": "deletion_queued"}

    # ---- Notas pessoais ----
    @application.get(
        f"/{API_VERSION}/sources/{{source_id}}/notes",
        response_model=list[NoteOut],
    )
    def list_notes(
        source_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        source = runtime.sources.get_source(source_id)
        if not source:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )
        return [_as_dict(item) for item in runtime.notes.list_notes(source_id)]

    @application.post(
        f"/{API_VERSION}/sources/{{source_id}}/notes",
        response_model=NoteOut,
        status_code=201,
    )
    def create_note(
        source_id: str,
        payload: NoteCreate,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        source = runtime.sources.get_source(source_id)
        if not source:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Fonte não encontrada.",
                status_code=404,
            )
        if payload.insight_id is not None:
            with runtime.db.connect() as conn:
                insight_row = conn.execute(
                    """
                    SELECT i.id
                    FROM insights i
                    JOIN runs r ON r.id = i.run_id
                    WHERE i.id = ? AND r.source_id = ?
                    """,
                    (payload.insight_id, source_id),
                ).fetchone()
            if insight_row is None:
                raise DestiladorError(
                    ErrorCode.NOT_FOUND,
                    "Insight não encontrado para esta fonte.",
                    status_code=404,
                )
        created = runtime.notes.create_note(
            source_id=source_id,
            note=payload.note,
            insight_id=payload.insight_id,
        )
        return _as_dict(created)

    @application.delete(
        f"/{API_VERSION}/notes/{{note_id}}",
        response_model=NoteDeleteOut,
    )
    def delete_note(
        note_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        deleted = runtime.notes.delete_note(note_id)
        if deleted is False:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Nota não encontrada.",
                status_code=404,
            )
        return {"id": note_id, "deleted": True}

    # ---- Coleções salvas e tags leves ----
    @application.get(
        f"/{API_VERSION}/collections",
        response_model=list[CollectionOut],
    )
    def list_collections(
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        return [_as_dict(item) for item in runtime.collections.list_collections()]

    @application.post(
        f"/{API_VERSION}/collections",
        response_model=CollectionOut,
        status_code=201,
    )
    def create_collection(
        payload: CollectionCreateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(
            runtime.collections.create_collection(
                name=payload.name,
                description=payload.description,
            )
        )

    @application.patch(
        f"/{API_VERSION}/collections/{{collection_id}}",
        response_model=CollectionOut,
    )
    def rename_collection(
        collection_id: str,
        payload: CollectionUpdateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(
            runtime.collections.rename_collection(
                collection_id,
                name=payload.name,
                description=payload.description,
            )
        )

    @application.delete(
        f"/{API_VERSION}/collections/{{collection_id}}",
        response_model=CollectionDeleteOut,
    )
    def delete_collection(
        collection_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        deleted = runtime.collections.delete_collection(collection_id)
        if not deleted:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Coleção não encontrada.",
                status_code=404,
            )
        return {"id": collection_id, "deleted": True}

    @application.post(
        f"/{API_VERSION}/collections/{{collection_id}}/sources",
        response_model=CollectionSourcesMutateOut,
    )
    def attach_collection_sources(
        collection_id: str,
        payload: BulkSourceLinksIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.collections.attach_sources(collection_id, payload.source_ids))

    @application.post(
        f"/{API_VERSION}/collections/{{collection_id}}/sources/detach",
        response_model=CollectionSourcesMutateOut,
    )
    def detach_collection_sources(
        collection_id: str,
        payload: BulkSourceLinksIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.collections.detach_sources(collection_id, payload.source_ids))

    @application.delete(
        f"/{API_VERSION}/collections/{{collection_id}}/sources/{{source_id}}",
        response_model=CollectionSourcesMutateOut,
    )
    def detach_single_collection_source(
        collection_id: str,
        source_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.collections.detach_sources(collection_id, [source_id]))

    @application.get(
        f"/{API_VERSION}/tags",
        response_model=list[TagOut],
    )
    def list_tags(
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        return [_as_dict(item) for item in runtime.tags.list_tags()]

    @application.post(
        f"/{API_VERSION}/tags",
        response_model=TagOut,
        status_code=201,
    )
    def create_tag(
        payload: TagCreateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.tags.create_tag(name=payload.name))

    @application.patch(
        f"/{API_VERSION}/tags/{{tag_id}}",
        response_model=TagOut,
    )
    def rename_tag(
        tag_id: str,
        payload: TagUpdateIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.tags.rename_tag(tag_id, name=payload.name))

    @application.delete(
        f"/{API_VERSION}/tags/{{tag_id}}",
        response_model=TagDeleteOut,
    )
    def delete_tag(
        tag_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        deleted = runtime.tags.delete_tag(tag_id)
        if not deleted:
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Tag não encontrada.",
                status_code=404,
            )
        return {"id": tag_id, "deleted": True}

    @application.post(
        f"/{API_VERSION}/tags/{{tag_id}}/sources",
        response_model=TagSourcesMutateOut,
    )
    def attach_tag_sources(
        tag_id: str,
        payload: BulkSourceLinksIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.tags.attach_sources(tag_id, payload.source_ids))

    @application.post(
        f"/{API_VERSION}/tags/{{tag_id}}/sources/detach",
        response_model=TagSourcesMutateOut,
    )
    def detach_tag_sources(
        tag_id: str,
        payload: BulkSourceLinksIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.tags.detach_sources(tag_id, payload.source_ids))

    @application.delete(
        f"/{API_VERSION}/tags/{{tag_id}}/sources/{{source_id}}",
        response_model=TagSourcesMutateOut,
    )
    def detach_single_tag_source(
        tag_id: str,
        source_id: str,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        return _as_dict(runtime.tags.detach_sources(tag_id, [source_id]))

    # ---- Backups e restore em staging ----
    @application.get(
        f"/{API_VERSION}/backups",
        response_model=list[BackupOut],
    )
    def list_backups(
        _session: dict[str, Any] = auth_dep,
    ) -> list[dict[str, Any]]:
        runtime = get_runtime()
        raw_items = runtime.db.list_backups(runtime.config.backups_dir)
        return [_build_backup_response(item) for item in raw_items]

    @application.post(
        f"/{API_VERSION}/backups",
        response_model=BackupOut,
        status_code=201,
    )
    def create_backup(
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        runtime = get_runtime()
        raw = runtime.db.backup(runtime.config.backups_dir)
        return _build_backup_response(raw)

    @application.post(
        f"/{API_VERSION}/backups/restore",
        response_model=BackupRestoreOut,
    )
    def restore_backup(
        payload: BackupRestoreIn,
        _session: dict[str, Any] = auth_dep,
    ) -> dict[str, Any]:
        safe_name = _validate_safe_backup_filename(payload.filename)
        runtime = get_runtime()
        backups_root = runtime.config.backups_dir.resolve()
        candidate = (backups_root / safe_name).resolve()

        if candidate.parent != backups_root:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Nome de arquivo de backup inválido.",
                status_code=400,
            )
        if not candidate.exists() or not candidate.is_file():
            raise DestiladorError(
                ErrorCode.NOT_FOUND,
                "Backup não encontrado.",
                status_code=404,
            )

        raw = _strip_absolute_paths(
            _as_dict(
                runtime.db.restore_from_staging(
                    candidate,
                    expected_sha256=payload.expected_sha256,
                )
            )
        )
        return {
            "status": str(raw.get("status", "restored")),
            "filename": safe_name,
            "integrity_check": raw.get("integrity_check"),
            "sha256": raw.get("db_sha256") or raw.get("sha256"),
        }

    rt = get_runtime()
    blobs = BlobStore(rt.config.data_dir / "blobs")
    exports_dir = rt.config.data_dir / "exports"
    application.include_router(create_ingest_router(rt.db, blobs, require_auth))
    application.include_router(create_highlights_router(rt.db, blobs, require_auth))
    application.include_router(create_jobs_router(rt.db, require_auth))
    application.include_router(create_sources_url_router(rt.db, require_auth))
    application.include_router(create_insights_router(rt.db, require_auth))
    application.include_router(
        create_search_router(rt.db, blobs, require_auth, exports_dir=exports_dir)
    )
    application.include_router(create_qa_export_router(rt.db, exports_dir, require_auth))

    return application


app = create_app()
