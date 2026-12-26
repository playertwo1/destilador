# Guia de Empacotamento e Conexão Segura — Android ↔ Motor Windows

Este documento cobre o empacotamento Android (F4 / PR-09), o pareamento privado revogável entre o cliente Flutter Android e o motor local Windows, as regras de transporte seguro e o registro real dos checks nesta máquina.

## 1. Transporte seguro (obrigatório)

O cliente Android conecta-se ao motor Destilador rodando no Windows. **Nunca abra portas públicas no roteador nem exponha HTTP puro em redes públicas.**

Opções recomendadas (mantendo a API FastAPI vinculada exclusivamente a `127.0.0.1:8765`):
- **Túnel privado autenticado via Tailscale Serve (preferencial):** no host Windows, publique apenas dentro da sua tailnet com TLS automático apontando para o loopback local:
  ```powershell
  tailscale serve --bg 8765
  ```
  Em seguida, configure o app Android com a URL `https://<maquina>.<tailnet>.ts.net` (ou utilize WireGuard privado com proxy TLS).
- **LAN privada com proxy reverso TLS local (Caddy / Nginx):** em rede doméstica confiável, configure o proxy reverso local para terminar HTTPS e encaminhar para `http://127.0.0.1:8765`, sem expor HTTP puro nem abrir portas no roteador:
  ```caddyfile
  destilador.local {
      tls internal
      reverse_proxy 127.0.0.1:8765
  }
  ```

## 2. Pareamento privado revogável (AC-17)

Fluxo de autenticação entre o Android e o motor Windows:

1. **Emissão de código (no host Windows autenticado):**
   ```http
   POST /v1/auth/pairing/code
   Authorization: Bearer <token-bootstrap-ou-sessao>
   Content-Type: application/json

   { "ttl_seconds": 300 }
   ```
   Retorna `201 Created` com `code` de **uso único** e tempo de expiração curto (30–900 s).

2. **Troca pelo token do dispositivo Android:**
   ```http
   POST /v1/auth/pairing/exchange
   Content-Type: application/json

   { "code": "<CODIGO>", "device_name": "android-pessoal" }
   ```
   - Protegido por rate limit em memória (5 falhas/min por IP; 20 falhas/min global → `429`).
   - Código é invalidado imediatamente após o primeiro uso; replay retorna `401`.
   - Retorna `201 Created` com `{ "id": "<session_id>", "token": "<bearer_token>", ... }`.
   - Nunca envie token em query string (`?token=...` é rejeitado com `401`).

3. **Uso e revogação:**
   - O app Android envia `Authorization: Bearer <bearer_token>` em todas as rotas autenticadas.
   - Para revogar um dispositivo:
     ```http
     DELETE /v1/auth/sessions/{session_id}
     Authorization: Bearer <token-bootstrap-ou-outra-sessao>
     ```
     Retorna `200 OK` com `{ "id": "<session_id>", "revoked": true }`. A próxima chamada com o token revogado retorna `401`.
   - **Restore de backup (M5):** ao executar `POST /v1/backups/restore`, todas as sessões anteriores são revogadas automaticamente no banco em staging; dispositivos Android devem realizar novo pareamento após a restauração.

## 3. Regra de SDK e assinatura (§15)

- Use **exclusivamente** o Flutter 3.47.9 fixado em `C:\Users\notefael\tools\flutter\bin\flutter.bat`.
- **Nunca** rotule build `debug` como `release`.
- **Nunca** versione arquivos `.jks`, `.keystore`, `key.properties` ou senhas no Git.
- `apps/client/android/app/build.gradle.kts` define `signingConfigs.release` lendo exclusivamente as variáveis de ambiente abaixo e **nunca** faz fallback silencioso para `signingConfigs.debug` quando uma tarefa `*Release` é solicitada sem keystore válido.
- Em `-Mode release`, `scripts/package_android.ps1` valida o keystore antes do build com `keytool -list` (recusando arquivos inválidos/falsos ou senha/alias incorretos) e, após o build, valida o certificado do APK com `apksigner verify --print-certs` (recusando `Android Debug`).

Variáveis obrigatórias para `-Mode release` (o arquivo keystore deve residir **fora** do repositório):
- `DESTILADOR_ANDROID_KEYSTORE` (caminho absoluto do `.jks`/`.keystore` fora do repo)
- `DESTILADOR_ANDROID_KEYSTORE_PASSWORD`
- `DESTILADOR_ANDROID_KEY_ALIAS`
- `DESTILADOR_ANDROID_KEY_PASSWORD`

Se qualquer uma estiver ausente (ou se o arquivo não existir / estiver dentro do repo), `scripts/package_android.ps1 -Mode release` aborta explicitamente com **exit code 2**.

## 4. Comandos de empacotamento

O script `scripts/package_android.ps1` resolve o binário do Flutter na ordem `-FlutterBin` → `$env:FLUTTER_BIN` → `flutter` no `PATH` e não grava caminhos da máquina local em `manifest.json`. Antes de empacotar, valide o alinhamento de versão entre Python e Flutter:

```powershell
# Validar consistência de versões entre manifestos
python scripts/check_versions.py

# Apenas validar pré-requisitos (sem build Gradle)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_android.ps1 -CheckOnly

# Build debug-smoke (NÃO é release)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_android.ps1 -Mode debug

# Build release assinado (falha com exit 2 se variáveis/keystore ausentes)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_android.ps1 -Mode release
```

Em CI, o workflow `.github/workflows/release.yml` (`workflow_dispatch`) decodifica o keystore apenas dentro do ambiente protegido `release` para um arquivo temporário fora do checkout, executa todas as validações da §15 (`keytool` e `apksigner`), remove o arquivo temporário em `if: always()`, gera atestação SLSA (`actions/attest-build-provenance`) e cria um Draft GitHub Release aguardando aprovação manual.

Saídas em `dist/android/`:
- `destilador-<version>-android-debug-smoke.apk` (modo `debug`) ou `destilador-<version>-android-release.apk` (modo `release`)
- `SHA256SUMS.txt`
- `manifest.json` (contendo `mode`, `label`, `signed`, `sha256`, `bytes`, `built_at_utc`)

## 5. Registro de validação real nesta máquina (2026-12-25)

### `scripts/package_android.ps1 -CheckOnly` — **PASS (exit 0)**
```text
[OK] Flutter: 3.47.9 em C:\Users\notefael\tools\flutter\bin\flutter.bat
[OK] Android SDK: C:\Users\notefael\AppData\Local\Android\Sdk
[OK] Java: C:\Users\notefael\AppData\Local\Programs\jdk-21.0.12.1+1\bin\java.exe
[OK] Gradle Wrapper: C:\Users\notefael\projetos\destilador\apps\client\android\gradlew.bat
[OK] AndroidManifest INTERNET: Permissao android.permission.INTERNET presente
[OK] Seguranca Keystores: Nenhum .jks, .keystore ou key.properties encontrado no repo
[package_android] CheckOnly concluido: pre-requisitos OK.
```

### `scripts/package_android.ps1 -Mode release` (sem keystore) — **PASS (exit 2 esperado, §15)**
Validado em `tests/integration/test_e2e_full_journey.py::test_package_android_release_refuses_without_signing_keys`.

### `scripts/package_android.ps1 -Mode debug` (`assembleDebug`) — **PASS (exit 0, rótulo `debug-smoke`, `signed=False`)**
```text
Running Gradle task 'assembleDebug'...                            533,3s
√ Built build\app\outputs\flutter-apk\app-debug.apk
[package_android] Artefato gerado: C:\Users\notefael\projetos\destilador\dist\android\destilador-1.0.0-android-debug-smoke.apk
[package_android] Rotulo: debug-smoke (signed=False)
[package_android] SHA256: d7222e1a3d7e9cef9df636e8fcceedea6b54e03c2212df3ae7d97c5e0c8ff759
[package_android] Manifest: C:\Users\notefael\projetos\destilador\dist\android\manifest.json
```
