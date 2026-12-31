"""Schemas Pydantic v2 e helpers de domínio do Destilador."""

import re
from datetime import UTC, datetime
from typing import Literal
from uuid import uuid4

from pydantic import BaseModel, ConfigDict, Field, field_validator

from packages.domain.errors import ErrorCode

_LANG_TAG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{1,15}$")


def new_uuid() -> str:
    """Gera um identificador UUID v4 em formato string."""
    return str(uuid4())


def utc_now_iso() -> str:
    """Retorna o timestamp UTC atual em ISO 8601 com sufixo Z."""
    return datetime.now(UTC).isoformat().replace("+00:00", "Z")


class ErrorDetail(BaseModel):
    """Detalhe interno do envelope de erro da API."""

    code: ErrorCode
    message: str
    retryable: bool = False
    request_id: str | None = None


class ErrorEnvelope(BaseModel):
    """Envelope padronizado de erro conforme §8."""

    error: ErrorDetail


class CollectionSummaryOut(BaseModel):
    """Resumo compacto de uma coleção vinculada a uma fonte."""

    id: str
    name: str


class TagSummaryOut(BaseModel):
    """Resumo compacto de uma tag vinculada a uma fonte."""

    id: str
    name: str


class CollectionOut(BaseModel):
    """Representação pública de uma coleção salva."""

    id: str
    name: str
    description: str = ""
    source_count: int = 0
    created_at: str
    updated_at: str


class TagOut(BaseModel):
    """Representação pública de uma tag leve."""

    id: str
    name: str
    source_count: int = 0
    created_at: str
    updated_at: str


class SourceOut(BaseModel):
    """Representação pública de uma fonte."""

    id: str
    kind: str
    canonical_url: str | None = None
    external_id: str | None = None
    title: str
    duration_ms: int | None = None
    language: str = "pt-BR"
    permission_basis: str
    created_at: str
    deleted_at: str | None = None
    status: str = "ready"
    active_job_id: str | None = None
    insights_count: int = 0
    progress: float | None = None
    collections: list[CollectionSummaryOut] = Field(default_factory=list)
    tags: list[TagSummaryOut] = Field(default_factory=list)


class LensOut(BaseModel):
    """Representação pública de uma lente de extração."""

    id: str
    key: str
    title: str
    description: str
    prompt: str
    output_schema_version: str = "1.0"
    version: int = 1
    enabled: bool = True
    is_custom: bool = False


class LensUpdateIn(BaseModel):
    """Payload de atualização de lente personalizada."""

    model_config = ConfigDict(extra="forbid")

    title: str = Field(min_length=1, max_length=120)
    description: str = Field(min_length=1, max_length=500)
    prompt: str = Field(min_length=1, max_length=20_000)


class LensDeleteOut(BaseModel):
    """Resposta de exclusão ou desativação de lente personalizada."""

    id: str
    deleted: bool = True


class NoteCreate(BaseModel):
    """Payload de criação de nota pessoal."""

    note: str = Field(min_length=1, max_length=10_000)
    insight_id: str | None = None


class NoteOut(BaseModel):
    """Representação pública de uma nota pessoal."""

    id: str
    source_id: str
    insight_id: str | None = None
    note: str
    created_at: str


class HighlightCreate(BaseModel):
    """Payload de criação de destaque manual ancorado em segmento."""

    model_config = ConfigDict(extra="forbid")

    segment_id: str = Field(min_length=1, max_length=128)
    note: str | None = Field(default=None, max_length=10_000)
    quote: str | None = Field(default=None, max_length=10_000)


class HighlightUpdateIn(BaseModel):
    """Payload de atualização não destrutiva da nota de um destaque manual."""

    model_config = ConfigDict(extra="forbid")

    note: str | None = Field(default=None, max_length=10_000)


class HighlightOut(BaseModel):
    """Representação pública de um destaque manual de transcrição."""

    id: str
    source_id: str
    source_title: str | None = None
    transcript_id: str
    segment_id: str
    start_ms: int
    end_ms: int
    formatted_range: str
    quote: str
    note: str | None = None
    review_status: str = "active"
    review_count: int = 0
    last_reviewed_at: str | None = None
    next_review_at: str | None = None
    created_at: str


class HighlightReviewIn(BaseModel):
    """Ação de revisão diária de um destaque."""

    model_config = ConfigDict(extra="forbid")

    action: Literal["keep", "mastered", "archive"]


class HighlightListOut(BaseModel):
    """Lista paginada de destaques globais."""

    items: list[HighlightOut]
    total: int
    limit: int
    offset: int
    has_more: bool


class HighlightDeleteOut(BaseModel):
    """Resposta de exclusão de destaque manual."""

    id: str
    deleted: bool = True


class SettingsOut(BaseModel):
    """Configurações não secretas da aplicação."""

    default_language: str = "pt-BR"
    provider_profile: str = "local_ollama"
    asr_model: str = "small"
    max_upload_bytes: int = 2 * 1024 * 1024 * 1024
    max_duration_minutes: int = 180
    remote_enabled: bool = False
    integrations_enabled: bool = False
    export_markdown_preset: str = "default"
    export_include_frontmatter: bool = False
    export_filename_pattern: str = "title_slug"
    youtube_preferred_languages: list[str] = Field(default_factory=lambda: ["pt-BR", "pt", "en"])
    updated_at: str | None = None


class SettingsPatch(BaseModel):
    """Atualização parcial validada de configurações não secretas."""

    model_config = ConfigDict(extra="forbid")

    default_language: str | None = Field(default=None, min_length=2, max_length=16)
    provider_profile: str | None = Field(default=None, min_length=1, max_length=64)
    asr_model: str | None = Field(default=None, min_length=1, max_length=64)
    max_upload_bytes: int | None = Field(default=None, ge=1)
    max_duration_minutes: int | None = Field(default=None, ge=1)
    remote_enabled: bool | None = None
    integrations_enabled: bool | None = None
    export_markdown_preset: Literal["default", "obsidian", "logseq", "minimal"] | None = None
    export_include_frontmatter: bool | None = None
    export_filename_pattern: Literal["export_id", "title_slug", "date_title_slug"] | None = None
    youtube_preferred_languages: list[str] | None = Field(default=None, min_length=1, max_length=20)

    @field_validator("youtube_preferred_languages")
    @classmethod
    def _validate_youtube_preferred_languages(cls, value: list[str] | None) -> list[str] | None:
        if value is None:
            return None
        cleaned: list[str] = []
        seen: set[str] = set()
        for raw in value:
            tag = raw.strip().replace("_", "-")
            if not tag or not _LANG_TAG_RE.match(tag):
                raise ValueError(
                    f"Código de idioma inválido em youtube_preferred_languages: '{raw}'."
                )
            lowered = tag.lower()
            if lowered not in seen:
                seen.add(lowered)
                cleaned.append(tag)
        if not cleaned:
            raise ValueError("youtube_preferred_languages deve conter ao menos um idioma válido.")
        return cleaned


class BackupOut(BaseModel):
    """Metadados públicos de backup sem expor caminhos absolutos."""

    backup_id: str
    filename: str
    db_sha256: str
    bytes: int
    created_at: str


class SessionOut(BaseModel):
    """Representação pública de uma sessão autenticada."""

    id: str
    label: str
    created_at: str
    expires_at: str
    revoked_at: str | None = None


class PairingCodeOut(BaseModel):
    """Código temporário de pareamento gerado para cliente remoto."""

    code: str
    expires_at: str


class PairingExchangeIn(BaseModel):
    """Payload de troca de código de pareamento por sessão."""

    code: str = Field(min_length=4, max_length=64)
    device_name: str = Field(min_length=1, max_length=120)
