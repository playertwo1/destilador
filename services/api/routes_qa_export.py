"""Rotas FastAPI de Q&A citado, exportação segura, teste de provedores e integrações off."""

from __future__ import annotations

import os
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx
from fastapi import APIRouter, Depends, Query
from fastapi.responses import FileResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.exporter import create_export, resolve_export_file
from packages.providers.llm import DEFAULT_OLLAMA_BASE_URL
from packages.providers.qa import (
    answer_question,
    delete_qa_session,
    get_qa_session,
    list_qa_sessions,
)
from packages.storage.db import Database
from packages.storage.repositories import SettingsRepository

_LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})
_VALID_INTEGRATIONS = frozenset({"lumen", "segundamente"})
_VALID_PROVIDER_PROFILES = frozenset({"mock", "ollama", "remote_openai", "remote_gemini"})


class QaRequestIn(BaseModel):
    """Payload de pergunta citada sobre a biblioteca ou escopo selecionado."""

    model_config = ConfigDict(extra="forbid")

    question: str = Field(max_length=2000)
    scope_source_ids: list[str] | None = None
    collection_id: str | None = Field(default=None, max_length=128)
    tag_ids: list[str] | None = None
    session_id: str | None = Field(default=None, max_length=128)
    max_evidences: int = Field(default=10, ge=1, le=25)

    @field_validator("scope_source_ids")
    @classmethod
    def _validate_scope_len(cls, value: list[str] | None) -> list[str] | None:
        if value is not None and len(value) > 500:
            raise ValueError("scope_source_ids aceita no máximo 500 itens.")
        return value

    @field_validator("tag_ids")
    @classmethod
    def _validate_tag_ids_len(cls, value: list[str] | None) -> list[str] | None:
        if value is not None and len(value) > 100:
            raise ValueError("tag_ids aceita no máximo 100 itens.")
        return value


class ExportCreateIn(BaseModel):
    """Payload de criação de exportação MD/TXT/JSON/SRT/ZIP."""

    model_config = ConfigDict(extra="forbid")

    source_id: str | None = Field(default=None, max_length=128)
    scope_source_ids: list[str] | None = None
    collection_id: str | None = Field(default=None, max_length=128)
    tag_ids: list[str] | None = None
    format: str = Field(default="md", max_length=16)
    include_transcript: bool = False
    include_timestamps: bool = True
    include_insights: bool = True
    include_highlights: bool = True
    include_notes: bool = True
    markdown_preset: str = Field(default="default", max_length=32)
    include_frontmatter: bool | None = None
    filename_pattern: str = Field(default="export_id", max_length=32)

    @field_validator("scope_source_ids")
    @classmethod
    def _validate_scope_len(cls, value: list[str] | None) -> list[str] | None:
        if value is not None and len(value) > 500:
            raise ValueError("scope_source_ids aceita no máximo 500 itens.")
        return value

    @field_validator("tag_ids")
    @classmethod
    def _validate_tag_ids_len(cls, value: list[str] | None) -> list[str] | None:
        if value is not None and len(value) > 100:
            raise ValueError("tag_ids aceita no máximo 100 itens.")
        return value


class ProviderTestIn(BaseModel):
    """Payload de teste de perfil de provedor sem persistência nem eco de segredos."""

    model_config = ConfigDict(extra="forbid")

    profile: str = Field(min_length=1, max_length=64)
    base_url: str | None = Field(default=None, max_length=512)
    model: str | None = Field(default=None, max_length=128)
    api_key: str | None = Field(default=None, max_length=512)


class IntegrationPayloadIn(BaseModel):
    """Payload opcional para preview/envio de integração externa (off por padrão)."""

    model_config = ConfigDict(extra="forbid")

    source_id: str | None = Field(default=None, max_length=128)
    export_id: str | None = Field(default=None, max_length=128)
    consent: bool = False


class QaSessionReferenceOut(BaseModel):
    """Referência/citação de segmento retornada em mensagens de sessão de Q&A."""

    model_config = ConfigDict(extra="allow")

    source_id: str
    source_title: str | None = None
    segment_id: str | None = None
    start_ms: int | None = None
    end_ms: int | None = None
    quote: str = ""
    locator: str | None = None
    kind: str | None = None


class QaSessionMessageOut(BaseModel):
    """Mensagem individual (usuário ou assistente) de uma sessão de Q&A."""

    id: str
    role: str
    body: str
    references: list[QaSessionReferenceOut] = Field(default_factory=list)
    status: str | None = None
    model_id: str | None = None
    created_at: str


class QaSessionDetailOut(BaseModel):
    """Detalhe tipado de uma sessão de Q&A (`GET /v1/qa/sessions/{session_id}`)."""

    id: str
    title: str
    scope: dict[str, Any] = Field(default_factory=dict)
    message_count: int
    turn_count: int
    created_at: str
    updated_at: str
    messages: list[QaSessionMessageOut] = Field(default_factory=list)


def _validate_loopback_url(base_url: str) -> str:
    normalized = base_url.rstrip("/")
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in normalized):
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "URL de provedor contém caracteres de controle inválidos.",
            status_code=422,
        )
    try:
        parsed = urlsplit(normalized)
        _ = parsed.port
        host = (parsed.hostname or "").lower().rstrip(".")
    except ValueError as exc:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "URL de provedor inválida.",
            status_code=422,
        ) from exc
    if parsed.scheme.lower() not in {"http", "https"} or host not in _LOOPBACK_HOSTS:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "O perfil ollama aceita apenas host de loopback (127.0.0.1, localhost ou ::1).",
            status_code=403,
        )
    return normalized


def _ensure_integration_enabled(db: Database, destination: str) -> None:
    if destination not in _VALID_INTEGRATIONS:
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            f"Destino de integração desconhecido: {destination}.",
            status_code=404,
        )
    settings = SettingsRepository(db).get_settings()
    if not bool(settings.get("integrations_enabled", False)):
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            "Integração desativada por padrão.",
            status_code=403,
        )


def create_qa_export_router(
    db: Database,
    exports_dir: Path,
    auth_dep: Any,
) -> APIRouter:
    """Cria o router autenticado de Q&A, exportações, teste de provedor e integrações."""
    router = APIRouter(dependencies=[Depends(auth_dep)])
    resolved_exports_dir = Path(exports_dir)

    @router.post("/v1/qa")
    def qa_endpoint(payload: QaRequestIn) -> dict[str, Any]:
        return answer_question(
            db,
            payload.question,
            scope_source_ids=payload.scope_source_ids,
            collection_id=payload.collection_id,
            tag_ids=payload.tag_ids,
            session_id=payload.session_id,
            max_evidences=payload.max_evidences,
        )

    @router.get("/v1/qa/sessions")
    def list_qa_sessions_endpoint(
        limit: int = Query(default=20, ge=1, le=100),
        offset: int = Query(default=0, ge=0),
    ) -> dict[str, Any]:
        return list_qa_sessions(db, limit=limit, offset=offset)

    @router.get("/v1/qa/sessions/{session_id}", response_model=QaSessionDetailOut)
    def get_qa_session_endpoint(session_id: str) -> dict[str, Any]:
        return get_qa_session(db, session_id)

    @router.delete("/v1/qa/sessions/{session_id}")
    def delete_qa_session_endpoint(session_id: str) -> dict[str, Any]:
        return delete_qa_session(db, session_id)

    @router.post("/v1/exports", status_code=201)
    def create_export_endpoint(payload: ExportCreateIn) -> dict[str, Any]:
        return create_export(
            db,
            resolved_exports_dir,
            source_id=payload.source_id,
            scope_source_ids=payload.scope_source_ids,
            collection_id=payload.collection_id,
            tag_ids=payload.tag_ids,
            fmt=payload.format,
            include_transcript=payload.include_transcript,
            include_timestamps=payload.include_timestamps,
            include_insights=payload.include_insights,
            include_highlights=payload.include_highlights,
            include_notes=payload.include_notes,
            markdown_preset=payload.markdown_preset,
            include_frontmatter=payload.include_frontmatter,
            filename_pattern=payload.filename_pattern,
        )

    @router.get("/v1/exports/{export_id}/download")
    def download_export_endpoint(export_id: str) -> FileResponse:
        file_path, safe_filename, media_type = resolve_export_file(
            db,
            resolved_exports_dir,
            export_id,
        )
        return FileResponse(
            path=str(file_path),
            media_type=media_type,
            headers={
                "Content-Disposition": f'attachment; filename="{safe_filename}"',
            },
        )

    @router.post("/v1/providers/test")
    def test_provider_endpoint(payload: ProviderTestIn) -> dict[str, Any]:
        profile = payload.profile.strip().lower()
        if profile not in _VALID_PROVIDER_PROFILES:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"Perfil de provedor inválido: {profile}.",
                status_code=422,
            )

        if profile == "mock":
            return {
                "profile": "mock",
                "status": "configured",
                "available": True,
                "remote": False,
                "message": "Provedor mock local pronto para execução offline.",
            }

        if profile == "ollama":
            target_url = _validate_loopback_url(payload.base_url or DEFAULT_OLLAMA_BASE_URL)
            try:
                with httpx.Client(timeout=2.0, trust_env=False) as client:
                    resp = client.get(f"{target_url}/api/tags")
                available = resp.status_code == 200
            except httpx.InvalidURL as exc:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "URL de provedor inválida.",
                    status_code=422,
                ) from exc
            except httpx.HTTPError:
                available = False
            return {
                "profile": "ollama",
                "status": "configured" if available else "unavailable",
                "available": available,
                "remote": False,
                "model": payload.model or "default",
                "message": (
                    "Servidor Ollama local acessível."
                    if available
                    else "Servidor Ollama local indisponível."
                ),
            }

        # Perfis remotos (remote_openai / remote_gemini): nunca ecoam nem persistem segredos
        settings = SettingsRepository(db).get_settings()
        remote_enabled = bool(settings.get("remote_enabled", False))
        env_key = ""
        if profile == "remote_openai":
            env_key = (
                os.environ.get("DESTILADOR_OPENAI_API_KEY")
                or os.environ.get("OPENAI_API_KEY")
                or ""
            ).strip()
        elif profile == "remote_gemini":
            env_key = (
                os.environ.get("DESTILADOR_GEMINI_API_KEY")
                or os.environ.get("GEMINI_API_KEY")
                or ""
            ).strip()
        has_credential = bool((payload.api_key and payload.api_key.strip()) or env_key)

        if not remote_enabled:
            return {
                "profile": profile,
                "status": "unavailable",
                "available": False,
                "remote": True,
                "has_credential": has_credential,
                "message": "Provedores remotos estão desativados nas configurações.",
            }

        if not has_credential:
            return {
                "profile": profile,
                "status": "unavailable",
                "available": False,
                "remote": True,
                "has_credential": False,
                "message": "Credencial ausente para testar o provedor remoto.",
            }

        return {
            "profile": profile,
            "status": "configured",
            "available": True,
            "remote": True,
            "has_credential": True,
            "model": payload.model or "default",
            "message": "Configuração remota validada sem exposição de credenciais.",
        }

    @router.post(
        "/v1/integrations/{destination}/preview",
        responses={
            403: {"description": "Integração desativada por padrão."},
            501: {
                "description": (
                    "Integração externa indisponível: conector de entrega ainda não implementado."
                )
            },
        },
        description=(
            "Indisponível até que um worker de entrega externa seja implementado. "
            "Retorna 403 quando integrations_enabled está desativado e 501 quando ativado."
        ),
    )
    def integration_preview_endpoint(
        destination: str,
        payload: IntegrationPayloadIn | None = None,
    ) -> dict[str, Any]:
        _ = payload
        dest = destination.strip().lower()
        _ensure_integration_enabled(db, dest)
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            "Integração externa indisponível: o conector de entrega ainda não foi implementado.",
            status_code=501,
        )

    @router.post(
        "/v1/integrations/{destination}/send",
        responses={
            403: {"description": "Integração desativada por padrão."},
            501: {
                "description": (
                    "Integração externa indisponível: conector de entrega ainda não implementado."
                )
            },
        },
        description=(
            "Indisponível até que um worker de entrega externa seja implementado. "
            "Retorna 403 quando integrations_enabled está desativado e 501 quando ativado."
        ),
    )
    def integration_send_endpoint(
        destination: str,
        payload: IntegrationPayloadIn | None = None,
    ) -> dict[str, Any]:
        _ = payload
        dest = destination.strip().lower()
        _ensure_integration_enabled(db, dest)
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            "Integração externa indisponível: o conector de entrega ainda não foi implementado.",
            status_code=501,
        )

    return router
