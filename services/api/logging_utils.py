"""Utilitários de log estruturado com redação de segredos e request_id."""

from __future__ import annotations

import json
import logging
import re
from collections.abc import Mapping
from datetime import UTC, datetime
from typing import Any

REDACTED = "[REDACTED]"

_SENSITIVE_KEY_NAMES = frozenset(
    {
        "authorization",
        "proxy-authorization",
        "bearer",
        "token",
        "access_token",
        "refresh_token",
        "bootstrap_token",
        "consent_token",
        "secret",
        "client_secret",
        "api_key",
        "apikey",
        "x-api-key",
        "password",
        "pairing_code",
    }
)

_BEARER_PATTERN = re.compile(r"(?i)\b(bearer)\s+[A-Za-z0-9._~+/=-]+")
_AUTH_HEADER_PATTERN = re.compile(
    r"(?i)(authorization['\"]?\s*[:=]\s*['\"]?)([^'\",\r\n}]+)"
)
_ESCAPED_JSON_SECRET_PATTERN = re.compile(
    r"(?i)(\\\"|\\')\b(x[-_]api[-_]key|token|access_token|refresh_token|bootstrap_token|"
    r"consent_token|api_key|apikey|secret|client_secret|password|pairing_code)\b"
    r"(\1\s*[:=]\s*)(\\\"|\\')((?:\\\\|(?!\4)[^\r\n])*)\4"
)
_QUOTED_SECRET_PATTERN = re.compile(
    r"(?i)(['\"]?)\b(x[-_]api[-_]key|token|access_token|refresh_token|bootstrap_token|"
    r"consent_token|api_key|apikey|secret|client_secret|password|pairing_code)\b"
    r"(\1\s*[:=]\s*)(['\"])((?:\\.|(?!\4)[^\r\n])*)\4"
)
_KV_SECRET_PATTERN = re.compile(
    r"(?i)\b(x[-_]api[-_]key|token|access_token|refresh_token|bootstrap_token|"
    r"consent_token|api_key|apikey|secret|client_secret|password|pairing_code)"
    r"((?:\\?['\"])?\s*[=:]\s*)(?!\\?['\"])([^&\s\",}\r\n]+)"
)


def is_sensitive_key(key: str) -> bool:
    normalized = key.strip().lower().replace("-", "_")
    if normalized in _SENSITIVE_KEY_NAMES:
        return True
    return any(
        marker in normalized
        for marker in ("api_key", "apikey", "secret", "password", "token", "authorization")
    )


def redact_text(value: str) -> str:
    """Remove tokens Bearer, headers Authorization/x-api-key e parâmetros sensíveis de texto."""
    sanitized = _BEARER_PATTERN.sub(rf"\1 {REDACTED}", value)
    sanitized = _AUTH_HEADER_PATTERN.sub(rf"\1{REDACTED}", sanitized)
    sanitized = _ESCAPED_JSON_SECRET_PATTERN.sub(rf"\1\2\3\4{REDACTED}\4", sanitized)
    sanitized = _QUOTED_SECRET_PATTERN.sub(rf"\1\2\3\4{REDACTED}\4", sanitized)
    sanitized = _KV_SECRET_PATTERN.sub(rf"\1\2{REDACTED}", sanitized)
    return sanitized


def redact_mapping(data: Mapping[str, Any]) -> dict[str, Any]:
    """Retorna cópia de dicionário com valores sensíveis redigidos."""
    result: dict[str, Any] = {}
    for key, value in data.items():
        if is_sensitive_key(str(key)):
            result[str(key)] = REDACTED
        elif isinstance(value, Mapping):
            result[str(key)] = redact_mapping(value)
        elif isinstance(value, str):
            result[str(key)] = redact_text(value)
        else:
            result[str(key)] = value
    return result


class RedactingFilter(logging.Filter):
    """Filtro que garante request_id e redige segredos antes da emissão do log."""

    def filter(self, record: logging.LogRecord) -> bool:
        if not hasattr(record, "request_id"):
            record.request_id = "-"

        try:
            rendered = record.getMessage()
        except Exception:
            rendered = str(record.msg)

        record.msg = redact_text(rendered)
        record.args = ()

        for attr in ("path", "query", "authorization", "headers"):
            if hasattr(record, attr):
                val = getattr(record, attr)
                if isinstance(val, str):
                    setattr(record, attr, redact_text(val))
                elif isinstance(val, Mapping):
                    setattr(record, attr, redact_mapping(val))

        return True


class JsonRedactingFormatter(logging.Formatter):
    """Formata LogRecord como JSON estruturado de linha única com redação."""

    def format(self, record: logging.LogRecord) -> str:
        payload: dict[str, Any] = {
            "timestamp": datetime.now(UTC).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "request_id": getattr(record, "request_id", "-"),
            "message": redact_text(record.getMessage()),
        }
        for key in ("method", "path", "status_code", "duration_ms"):
            if hasattr(record, key):
                value = getattr(record, key)
                payload[key] = redact_text(value) if isinstance(value, str) else value
        return json.dumps(payload, ensure_ascii=False)


def get_api_logger(name: str = "destilador.api") -> logging.Logger:
    """Retorna logger da API com filtro e formatador JSON redigido."""
    logger = logging.getLogger(name)
    if not any(isinstance(f, RedactingFilter) for f in logger.filters):
        logger.addFilter(RedactingFilter())
    if not logger.handlers:
        handler = logging.StreamHandler()
        handler.addFilter(RedactingFilter())
        handler.setFormatter(JsonRedactingFormatter())
        logger.addHandler(handler)
    logger.setLevel(logging.INFO)
    return logger
