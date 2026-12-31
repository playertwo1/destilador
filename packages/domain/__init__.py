"""Domínio e constantes centrais do Destilador."""

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import (
    BackupOut,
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
    new_uuid,
    utc_now_iso,
)
from packages.domain.version import API_VERSION, APP_VERSION

__all__ = [
    "API_VERSION",
    "APP_VERSION",
    "BackupOut",
    "DestiladorError",
    "ErrorCode",
    "ErrorDetail",
    "ErrorEnvelope",
    "LensDeleteOut",
    "LensOut",
    "LensUpdateIn",
    "NoteCreate",
    "NoteOut",
    "PairingCodeOut",
    "PairingExchangeIn",
    "SessionOut",
    "SettingsOut",
    "SettingsPatch",
    "SourceOut",
    "new_uuid",
    "utc_now_iso",
]
