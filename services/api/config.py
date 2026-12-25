"""Configuração da API local do Destilador."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path


def _default_data_dir() -> Path:
    local_app_data = os.environ.get("LOCALAPPDATA")
    if local_app_data:
        return Path(local_app_data) / "Destilador" / "data"
    return Path.home() / ".local" / "share" / "destilador" / "data"


@dataclass(frozen=True)
class ApiConfig:
    """Configuração de runtime da API local (sem expor tokens em repr/logs)."""

    data_dir: Path
    host: str = "127.0.0.1"
    port: int = 8765
    bootstrap_token: str | None = None

    def __repr__(self) -> str:
        token_state = "set" if self.bootstrap_token else "unset"
        return (
            f"ApiConfig(data_dir={self.data_dir!r}, host={self.host!r}, "
            f"port={self.port!r}, bootstrap_token=<{token_state}>)"
        )

    @property
    def db_path(self) -> Path:
        return self.data_dir / "destilador.db"

    @property
    def blobs_dir(self) -> Path:
        return self.data_dir / "blobs"

    @property
    def backups_dir(self) -> Path:
        return self.data_dir / "backups"

    @classmethod
    def from_env(
        cls,
        *,
        data_dir: Path | None = None,
        bootstrap_token: str | None = None,
    ) -> ApiConfig:
        env_data_dir = os.environ.get("DESTILADOR_DATA_DIR")
        resolved_data_dir = (
            Path(data_dir)
            if data_dir is not None
            else (Path(env_data_dir) if env_data_dir else _default_data_dir())
        )
        host = os.environ.get("DESTILADOR_HOST", "127.0.0.1")
        raw_port = os.environ.get("DESTILADOR_PORT", "8765")
        try:
            port = int(raw_port)
        except ValueError:
            port = 8765

        resolved_bootstrap = (
            bootstrap_token
            if bootstrap_token is not None
            else (os.environ.get("DESTILADOR_BOOTSTRAP_TOKEN") or None)
        )
        return cls(
            data_dir=resolved_data_dir,
            host=host,
            port=port,
            bootstrap_token=resolved_bootstrap,
        )
