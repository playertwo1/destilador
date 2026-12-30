# Trabalho no Destilador
Leia a especificação integral na pasta fonte e siga a ordem do ROADMAP.md. Use CLAUDE-SWARM.md para a implementação futura. Preserve anexos originais. Em conflito, registre a decisão e seu impacto antes de alterar contratos.

Uma unidade revisável por linha do roadmap. Seguir §§14–16 para testes, branches, revisão e entrega. Separar fixtures públicas de dados privados. Revisão humana para autenticação, workflows, migrações, chaves e saídas externas. Versão (SemVer), tag e release têm aprovação automática do dono quando o bump entra por PR, o CI está verde na `main` e o `CHANGELOG.md` e o `README.md` estão atualizados; isso inclui mesclar a PR do bump e publicar o rascunho da release. Não mesclar outras mudanças sem autorização específica.

Use Flutter 3.47.9 resolvido via `-FlutterBin`, `$env:FLUTTER_BIN` ou `PATH`. Não alterar nem instalar outro SDK. Se indisponível, registrar bloqueio.

## Qualidade local, pre-commit e empacotamento

- Instalar hooks locais (opcional, recomendado):
  ```bash
  pre-commit install
  pre-commit run --all-files
  ```
- Python (lint, formatação, tipos, versão, contrato OpenAPI, segredos e testes):
  ```bash
  ruff check .
  ruff format --check .
  mypy packages services
  python scripts/check_versions.py
  python scripts/check_openapi.py
  python scripts/check_secrets.py
  python scripts/check_workflows.py
  pytest -q
  ```
- Cliente Flutter (`apps/client`, com modo estrito em `analysis_options.yaml`):
  ```bash
  cd apps/client
  dart format --output=none --set-exit-if-changed lib test
  flutter analyze --no-pub
  flutter test --no-pub
  ```
- Scripts de empacotamento (`scripts/package_windows.ps1` e `scripts/package_android.ps1`) resolvem o binário do Flutter via `-FlutterBin`, `$env:FLUTTER_BIN` ou `PATH` (sem gravar caminhos locais em `manifest.json`). Em `scripts/package_android.ps1`, qualquer falha de preflight (verificação de `gradle-wrapper.properties`, SDK, manifest ou keystores) interrompe a execução antes de `flutter build apk`, inclusive fora de `-CheckOnly`.
- Releases são acionados manualmente via `.github/workflows/release.yml` (`workflow_dispatch`), executam primeiro o gate reutilizável de CI (`.github/workflows/ci.yml`) e a verificação de versão, exigem aprovação no ambiente `release` e geram proveniência SLSA antes do Draft GitHub Release.
