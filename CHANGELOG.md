# Changelog

Todas as mudanças notáveis do projeto Destilador serão documentadas neste arquivo.
O formato segue [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/) e
[Semantic Versioning](https://semver.org/lang/pt-BR/).

## [Unreleased]

## [0.1.0-alpha.1] - 2026-12-24

### Added
- Scaffold inicial do monorepo (§4.4) com `pyproject.toml`, pacotes `packages.domain`, `packages.providers`, `packages.storage`, `services.api` e `services.worker`.
- API FastAPI mínima com `GET /v1/health` retornando status, versão e estado básico dos componentes sem segredos.
- Stub CLI mínimo para `services.worker.main --check`.
- Scripts Windows (§15): `scripts/bootstrap.ps1`, `scripts/doctor.ps1` e `scripts/run.ps1`.
- Workflow de CI mínima em `.github/workflows/ci.yml` executando `ruff check .` e `pytest -q tests/unit`.
- Placeholders de documentação em `apps/client/README.md` e `docs/api/README.md`.
- Testes de smoke unitários em `tests/unit/test_smoke.py`.
