"""Resolvedor compartilhado de perfis de provedor LLM com gate de consentimento remoto."""

from __future__ import annotations

import os
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

from packages.domain.errors import DestiladorError, ErrorCode
from packages.providers.llm import (
    DEFAULT_OLLAMA_BASE_URL,
    DEFAULT_OLLAMA_MODEL,
    DEFAULT_REMOTE_MAX_COST_USD,
    BudgetGuard,
    LlmAdapter,
    MockLlmAdapter,
    OllamaLlmAdapter,
    RemoteLlmAdapter,
)
from packages.storage.db import Database
from packages.storage.repositories import SettingsRepository

SUPPORTED_MODEL_PROFILES: frozenset[str] = frozenset(
    {
        "local_default",
        "local",
        "local_ollama",
        "ollama",
        "mock",
        "remote_openai",
        "remote_gemini",
    }
)

REMOTE_MODEL_PROFILES: frozenset[str] = frozenset({"remote_openai", "remote_gemini"})

_PROFILE_ALIASES: dict[str, str] = {
    "local_default": "local_default",
    "local": "ollama",
    "local_ollama": "ollama",
    "ollama": "ollama",
    "mock": "mock",
    "remote_openai": "remote_openai",
    "remote_gemini": "remote_gemini",
}

DEFAULT_OPENAI_ENDPOINT = "https://api.openai.com/v1/chat/completions"
DEFAULT_OPENAI_MODEL = "gpt-4o-mini"
DEFAULT_GEMINI_ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
DEFAULT_GEMINI_MODEL = "gemini-2.0-flash"


@dataclass(frozen=True)
class ResolvedProviderProfile:
    """Resultado normalizado da resolução de perfil LLM."""

    requested: str | None
    canonical: str
    is_remote: bool
    remote_enabled: bool


def normalize_model_profile(raw: str | None) -> str:
    """Valida e normaliza um nome/alias de perfil LLM."""
    if raw is None:
        return "local_default"
    cleaned = str(raw).strip().lower()
    if not cleaned:
        return "local_default"
    mapped = _PROFILE_ALIASES.get(cleaned)
    if mapped is None:
        allowed = ", ".join(sorted(SUPPORTED_MODEL_PROFILES))
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"model_profile inválido: {raw!r}. Valores suportados: {allowed}.",
            status_code=422,
            retryable=False,
        )
    return mapped


def _has_saved_provider_profile(db: Database) -> bool:
    with db.connect() as conn:
        row = conn.execute(
            "SELECT 1 FROM app_settings WHERE key = 'provider_profile' LIMIT 1"
        ).fetchone()
    return row is not None


def _parse_positive_float(raw: str | None, default: float) -> float:
    if raw is None or not str(raw).strip():
        return default
    try:
        parsed = float(str(raw).strip())
        return parsed if parsed > 0 else default
    except ValueError:
        return default


def resolve_model_profile(
    db: Database,
    requested_profile: str | None = None,
    *,
    env: Mapping[str, str] | None = None,
    require_remote_consent: bool = True,
) -> ResolvedProviderProfile:
    """Resolve `model_profile` contra `app_settings` e fallback de ambiente com gate remoto."""
    environ = env if env is not None else os.environ
    settings = SettingsRepository(db).get_settings()
    remote_enabled = bool(settings.get("remote_enabled", False))

    normalized = normalize_model_profile(requested_profile)
    if normalized == "local_default":
        if _has_saved_provider_profile(db):
            saved_raw = settings.get("provider_profile")
            saved_norm = normalize_model_profile(str(saved_raw) if saved_raw is not None else None)
            if saved_norm != "local_default" and saved_norm not in REMOTE_MODEL_PROFILES:
                normalized = saved_norm
            else:
                env_provider = str(environ.get("DESTILADOR_LLM_PROVIDER", "")).strip()
                env_norm = normalize_model_profile(env_provider or "ollama")
                normalized = "ollama" if env_norm in REMOTE_MODEL_PROFILES else env_norm
        else:
            env_provider = str(environ.get("DESTILADOR_LLM_PROVIDER", "")).strip()
            if env_provider:
                env_norm = normalize_model_profile(env_provider)
                normalized = "ollama" if env_norm in REMOTE_MODEL_PROFILES else env_norm
            else:
                saved_raw = settings.get("provider_profile")
                saved_norm = normalize_model_profile(
                    str(saved_raw) if saved_raw is not None else None
                )
                normalized = (
                    "ollama"
                    if saved_norm == "local_default" or saved_norm in REMOTE_MODEL_PROFILES
                    else saved_norm
                )

    if normalized == "local_default":
        normalized = "ollama"

    is_remote = normalized in REMOTE_MODEL_PROFILES
    if is_remote and require_remote_consent and not remote_enabled:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            (
                "O uso de provedores remotos está desativado. "
                "Ative 'Permitir provedores remotos' em Ajustes ou escolha um modelo local."
            ),
            status_code=403,
            retryable=False,
        )

    return ResolvedProviderProfile(
        requested=requested_profile,
        canonical=normalized,
        is_remote=is_remote,
        remote_enabled=remote_enabled,
    )


def build_llm_adapter_for_profile(
    db: Database,
    params: Mapping[str, Any] | None = None,
    *,
    env: Mapping[str, str] | None = None,
) -> LlmAdapter:
    """Instancia `MockLlmAdapter`, `OllamaLlmAdapter` ou `RemoteLlmAdapter` conforme resolução."""
    environ = env if env is not None else os.environ
    raw_profile = params.get("model_profile") if isinstance(params, Mapping) else None
    requested = str(raw_profile) if raw_profile is not None else None

    resolved = resolve_model_profile(
        db,
        requested,
        env=environ,
        require_remote_consent=True,
    )

    if resolved.canonical == "mock":
        return MockLlmAdapter(
            mode="valid",
            model_name=environ.get("DESTILADOR_LLM_MODEL", "mock-lenses-v1"),
        )

    if resolved.canonical == "ollama":
        return OllamaLlmAdapter(
            base_url=environ.get("DESTILADOR_OLLAMA_BASE_URL", DEFAULT_OLLAMA_BASE_URL),
            model_name=environ.get("DESTILADOR_OLLAMA_MODEL", DEFAULT_OLLAMA_MODEL),
        )

    if resolved.canonical == "remote_openai":
        api_key = (
            environ.get("DESTILADOR_OPENAI_API_KEY") or environ.get("OPENAI_API_KEY") or ""
        ).strip()
        endpoint_url = (
            environ.get("DESTILADOR_OPENAI_ENDPOINT") or DEFAULT_OPENAI_ENDPOINT
        ).strip()
        model_name = (environ.get("DESTILADOR_OPENAI_MODEL") or DEFAULT_OPENAI_MODEL).strip()
    elif resolved.canonical == "remote_gemini":
        api_key = (
            environ.get("DESTILADOR_GEMINI_API_KEY") or environ.get("GEMINI_API_KEY") or ""
        ).strip()
        endpoint_url = (
            environ.get("DESTILADOR_GEMINI_ENDPOINT") or DEFAULT_GEMINI_ENDPOINT
        ).strip()
        model_name = (environ.get("DESTILADOR_GEMINI_MODEL") or DEFAULT_GEMINI_MODEL).strip()
    else:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            f"Provedor LLM não suportado: {resolved.canonical}.",
            status_code=422,
            retryable=False,
        )

    if not api_key:
        raise DestiladorError(
            ErrorCode.FORBIDDEN,
            f"Envio remoto bloqueado: credencial ausente para o perfil {resolved.canonical}.",
            status_code=403,
            retryable=False,
        )

    max_cost_usd = _parse_positive_float(
        environ.get("DESTILADOR_REMOTE_MAX_COST_USD"),
        DEFAULT_REMOTE_MAX_COST_USD,
    )
    estimated_cost_usd = _parse_positive_float(
        environ.get("DESTILADOR_REMOTE_ESTIMATED_COST_USD"),
        0.01,
    )
    return RemoteLlmAdapter(
        endpoint_url=endpoint_url,
        api_key=api_key,
        remote_consent_granted=True,
        budget_guard=BudgetGuard(max_cost_usd=max_cost_usd),
        estimated_cost_usd=estimated_cost_usd,
        provider_name=resolved.canonical,
        model_name=model_name,
    )
