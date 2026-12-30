"""Códigos de erro e exceção de domínio do Destilador."""

from enum import StrEnum


class ErrorCode(StrEnum):
    """Códigos de erro padronizados da API e camada de domínio."""

    VALIDATION_ERROR = "VALIDATION_ERROR"
    UNAUTHORIZED = "UNAUTHORIZED"
    FORBIDDEN = "FORBIDDEN"
    NOT_FOUND = "NOT_FOUND"
    CONFLICT = "CONFLICT"
    PAYLOAD_TOO_LARGE = "PAYLOAD_TOO_LARGE"
    SCHEMA_INVALID = "SCHEMA_INVALID"
    RATE_LIMITED = "RATE_LIMITED"
    SERVICE_UNAVAILABLE = "SERVICE_UNAVAILABLE"
    SOURCE_UNSUPPORTED = "SOURCE_UNSUPPORTED"
    INSUFFICIENT_EVIDENCE = "INSUFFICIENT_EVIDENCE"
    BACKUP_CORRUPT = "BACKUP_CORRUPT"
    INTERNAL_ERROR = "INTERNAL_ERROR"


class DestiladorError(Exception):
    """Exceção tipada do domínio, mapeável diretamente para respostas HTTP."""

    def __init__(
        self,
        code: ErrorCode,
        message: str,
        status_code: int = 400,
        retryable: bool = False,
        alternatives: list[str] | None = None,
    ) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.status_code = status_code
        self.retryable = retryable
        self.alternatives: list[str] = list(alternatives) if alternatives else []
