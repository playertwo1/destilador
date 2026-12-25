# ADR 0010 — Empacotamento Windows portável e política de assinatura Android (F4 / PR-09)

- **Status:** Aceita
- **Data:** 2026-12-25
- **Relacionado a:** `docs/DEPLOY_WINDOWS.md`, `docs/DEPLOY_ANDROID.md`, `scripts/package_windows.ps1`, `scripts/package_android.ps1`, `scripts/upgrade_rollback.ps1`, `apps/client/android/app/build.gradle.kts`, §15 da especificação técnica

## Contexto

Na entrega F4 / PR-09 precisamos distribuir o motor local + cliente desktop Windows sem exigir privilégios administrativos e, ao mesmo tempo, garantir empacotamento Android seguro com separação estrita entre `debug-smoke` e `release` assinado (§15).

## Decisão

### 1. Pacote Windows portável (ZIP reproduzível sem Admin) na release alpha/MVP
- Para a release `0.1.0-alpha.1` (MVP), o empacotamento Windows (`scripts/package_windows.ps1`) gera um **bundle ZIP portável** (`destilador-<version>-windows-x64.zip`) com execução 100% em espaço de usuário (`%LOCALAPPDATA%\Programs\Destilador` e dados persistentes em `%LOCALAPPDATA%\Destilador\data`), sem privilégios administrativos.
- O ZIP é gerado de forma **determinística/reproduzível** via Python `zipfile.ZipFile` (ordem lexicográfica por caminho relativo POSIX, `ZipInfo.date_time = (2026, 1, 1, 0, 0, 0)`, `ZIP_DEFLATED`) e acompanhado de `SHA256SUMS.txt` (UTF-8 sem BOM) e `manifest.json`.
- **Instalador EXE/MSIX assinado:** adiado até a obtenção de certificado Authenticode e aprovação humana explícita na etapa F4/PR-10, evitando binários instaladores não assinados que disparam bloqueios falsos de SmartScreen ou exigem elevação administrativa.

### 2. Política de assinatura Android (§15)
- `apps/client/android/app/build.gradle.kts` configura `signingConfigs.release` lendo exclusivamente variáveis de ambiente (`DESTILADOR_ANDROID_KEYSTORE`, `DESTILADOR_ANDROID_KEYSTORE_PASSWORD`, `DESTILADOR_ANDROID_KEY_ALIAS`, `DESTILADOR_ANDROID_KEY_PASSWORD`) e aborta com `GradleException` se qualquer tarefa `*Release` for executada sem keystore válido — **nunca** fazendo fallback silencioso para `signingConfigs.debug`.
- `scripts/package_android.ps1 -Mode release`:
  - Recusa ausência de variáveis, keystore dentro do repositório Git ou keystore inválido/corrompido via `keytool -list` (exit code `2`).
  - Valida o APK gerado com `apksigner verify --print-certs` e recusa certificados `Android Debug`.
- Builds de fumaça usam explicitamente `-Mode debug` com rótulo `debug-smoke` e `signed=false`.

### 3. Upgrade e rollback seguro do banco SQLite
- `scripts/upgrade_rollback.ps1` usa por padrão `destilador.db` (alinhado a `ApiConfig.from_env().db_path`), exige `-AllowNewDb` caso o banco não exista em `upgrade`, preserva `last_pre_upgrade_backup.json` quando não há migrações pendentes e já existe ponteiro válido, e recusa `rollback` sem `ExpectedSha256` ou manifest irmão válido.

## Consequências
- **Positivas:**
  - Instalação e atualização no Windows sem admin, com verificação determinística de integridade por hash SHA-256 idêntico entre builds.
  - Impossibilidade de publicar ou rotular um APK `debug` como `release`.
  - Proteção contra corrupção silenciosa ou perda do ponteiro de rollback em reexecuções idempotentes de `upgrade`.
- **Negativas / Riscos:**
  - Usuários Windows precisam extrair o ZIP manualmente até a entrega do instalador EXE/MSIX assinado na F4/PR-10.
