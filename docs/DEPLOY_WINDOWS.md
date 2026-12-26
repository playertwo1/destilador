# Deploy Windows (CPU, sem Admin) — Destilador

Guia operacional para instalação limpa, diagnóstico, empacotamento, verificação de integridade, upgrade seguro, rollback e desinstalação no Windows x64 **sem privilégios administrativos**.

## 1. Requisitos e caminhos fixos

- Windows 10/11 x64
- Python 3.11+ (<= 3.13)
- `ffmpeg` e `ffprobe` no `PATH`
- Espaço livre mínimo recomendado: 2 GB
- Flutter SDK fixado nesta máquina: `C:\Users\notefael\tools\flutter\bin\flutter.bat` (3.47.9)
- Dados persistentes do usuário: `%LOCALAPPDATA%\Destilador\data` (gravável sem admin)
- Não é necessária GPU nem permissão de administrador.

## 2. Instalação limpa (sem Admin)

1. Extraia o pacote portável `destilador-<version>-windows-x64.zip` (ou clone o repositório) em uma pasta gravável pelo usuário, por exemplo:
   ```powershell
   %LOCALAPPDATA%\Programs\Destilador
   ```
2. Crie o ambiente virtual e instale as dependências Python:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap.ps1
   ```
   Para incluir transcrição local em CPU (`faster-whisper`):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\bootstrap.ps1 -WithAsr
   ```
   > `bootstrap.ps1` não baixa modelos pesados automaticamente.

3. Execute o diagnóstico do ambiente:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1
   ```
   Para saída estruturada em JSON (útil para suporte e automação, sem expor tokens ou segredos):
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\doctor.ps1 -Json
   ```
   O `doctor.ps1` valida:
   - Versão do app (`packages/domain/version.py`)
   - Python 3.11+ e `.venv`
   - `ffmpeg` e `ffprobe`
   - SQLite com suporte a FTS5
   - Espaço livre em disco
   - `faster-whisper` (opcional) e `ollama` (opcional)
   - Flutter em `C:\Users\notefael\tools\flutter\bin\flutter.bat` (opcional em runtime)
   - Permissão de escrita sem admin em `%LOCALAPPDATA%\Destilador\data`
   - Status da API local em `http://127.0.0.1:8765/v1/health` (opcional)

   > **Privacidade/Segurança:** `doctor.ps1` (humano ou `-Json`) nunca lê, imprime ou envia tokens, chaves ou variáveis secretas (como `DESTILADOR_BOOTSTRAP_TOKEN`).

4. Inicie a API local e o worker:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run.ps1
   ```
   Por padrão, a API sobe em `http://127.0.0.1:8765` com `--no-access-log`. Se `DESTILADOR_BOOTSTRAP_TOKEN` não estiver definido, `run.ps1` gera um token efêmero e salva em `%LOCALAPPDATA%\Destilador\bootstrap.token` restrito ao usuário atual (`icacls`).

## 3. Empacotamento (`scripts/package_windows.ps1`)

Gera o bundle portável em `dist/windows/destilador-<version>-windows-x64/`:

```powershell
# Empacotamento completo (compila o cliente Flutter Windows release)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\package_windows.ps1

# Empacotamento rápido em CI / sem MSVC (apenas backend + scripts)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\package_windows.ps1 -SkipFlutterBuild
```

Parâmetros suportados:
- `-SkipFlutterBuild`: pula o `flutter build windows --release` (útil para CI ou máquinas sem MSVC).
- `-Version <x.y.z>`: sobrescreve a versão (padrão: `APP_VERSION` em `packages/domain/version.py`).
- `-OutDir <pasta>`: diretório de saída (padrão: `dist\windows`).
- `-FlutterBin <caminho>`: caminho explícito para o binário do Flutter (opcional; ordem de resolução: `-FlutterBin` → `$env:FLUTTER_BIN` → `flutter` no `PATH`).

Antes de empacotar, valide o alinhamento de versões entre Python e Flutter:
```powershell
python scripts/check_versions.py
```

Em CI, o workflow manual `.github/workflows/release.yml` (`workflow_dispatch`) executa `scripts/check_versions.py --expected <version>`, empacota Windows x64 e Android APK em runners limpos, gera atestações SLSA (`actions/attest-build-provenance`) e aguarda aprovação explícita no ambiente `release` antes de criar um Draft GitHub Release.

Artefatos gerados:
- `destilador-<version>-windows-x64/` — diretório portável com `services/`, `packages/`, `pyproject.toml`, `.env.example`, `scripts/` (`bootstrap.ps1`, `run.ps1`, `doctor.ps1`, `upgrade_rollback.ps1`), `INSTALL_README.txt` e `client/` (quando compilado sem `-SkipFlutterBuild`).
- `destilador-<version>-windows-x64.zip` — pacote compactado reproduzível (ordem POSIX determinística e timestamp fixo).
- `SHA256SUMS.txt` — hashes SHA-256 em UTF-8 sem BOM e ordem determinística (ZIP + todos os arquivos do bundle).
- `manifest.json` — metadados reproduzíveis (`app_version`, `platform`, `arch`, `requires_admin: false`, `flutter_included`, `preserves_data_dir`, `zip_sha256`, `files`).

Se o toolchain MSVC (`Desktop development with C++`) estiver ausente e `-SkipFlutterBuild` não for informado, `package_windows.ps1` falha com diagnóstico explícito e instruções para instalar o Visual Studio 2022 Build Tools (nunca simula um build).

## 4. Verificação de integridade (`SHA256SUMS.txt`)

Para conferir um arquivo específico no PowerShell:

```powershell
Get-FileHash -Algorithm SHA256 dist\windows\destilador-0.1.0-alpha.1-windows-x64.zip
```

Para validar todas as linhas de `dist\windows\SHA256SUMS.txt`:

```powershell
$Base = "dist\windows"
Get-Content (Join-Path $Base "SHA256SUMS.txt") | ForEach-Object {
    $expected, $rel = $_ -split "  ", 2
    $actual = (Get-FileHash -Algorithm SHA256 (Join-Path $Base $rel)).Hash.ToLowerInvariant()
    if ($actual -ne $expected.ToLowerInvariant()) {
        throw "SHA-256 divergente em $rel"
    }
}
Write-Host "Todos os hashes SHA-256 conferem."
```

## 5. Upgrade seguro e Rollback (`scripts/upgrade_rollback.ps1`)

### Upgrade

Verifica se existem migrações pendentes antes de criar backup ou atualizar o ponteiro `last_pre_upgrade_backup.json` (se não houver migração pendente e já existir ponteiro válido, preserva o ponteiro original sem sobrescrevê-lo). Quando há migração pendente (ou ainda não existe ponteiro), cria um backup consistente do SQLite via `Database.backup()` **antes** de executar `Database.migrate()`, grava o ponteiro sem segredos `last_pre_upgrade_backup.json` e valida `PRAGMA integrity_check`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action upgrade
```

Se o banco esperado ainda não existir, o upgrade falha com erro explícito (a menos que `-AllowNewDb` seja informado explicitamente para inicializar um banco novo).

Parâmetros opcionais:
- `-DataDir <pasta>` (padrão: `$env:DESTILADOR_DATA_DIR` ou `%LOCALAPPDATA%\Destilador\data`)
- `-BackupDir <pasta>` (padrão: `<DataDir>\pre_upgrade_backups`)
- `-DbName <arquivo>` (padrão: `destilador.db`, alinhado a `ApiConfig.db_path`)
- `-AllowNewDb`: permite inicializar um banco novo quando o arquivo ainda não existe

### Rollback

Lê `last_pre_upgrade_backup.json` (ou `-BackupFile <caminho>` com `-ExpectedSha256` ou manifest irmão `<stem>.manifest.json` / `manifest_*.json` — nunca restaura sem verificação de SHA-256), restaura o banco via `Database.restore_from_staging()` validando SHA-256, `integrity_check`, `foreign_key_check` e revogando sessões antigas para evitar reativação pós-restore:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action rollback
```

## 6. Desinstalação (preservando dados)

Para remover a aplicação **preservando todos os dados do usuário**:

1. Encerre a API, o worker e o cliente desktop.
2. Apague apenas a pasta de instalação do programa (ex.: `%LOCALAPPDATA%\Programs\Destilador`).
3. **Não** apague `%LOCALAPPDATA%\Destilador\data` — o banco SQLite, blobs e backups permanecem intactos para uma reinstalação futura.

Para remoção completa e intencional de dados, exclua manualmente `%LOCALAPPDATA%\Destilador\data` somente após exportar ou fazer backup do que deseja manter.

## 7. Evidência real de build Windows nesta máquina

| Item | Resultado |
| --- | --- |
| Comando | `C:\Users\notefael\tools\flutter\bin\flutter.bat build windows --release` em `apps\client` |
| Status | **PASS** (exit code `0`, `302.5s`) |
| Artefato | `apps\client\build\windows\x64\runner\Release\destilador_client.exe` |
| Tamanho | `91136` bytes |
| SHA-256 | `c256524867913de074ab15220323593f353c584631c851c5d408641baca35e83` |
| Testes automatizados | `ruff check` OK; `pytest -q tests/integration/test_packaging_and_rollback.py` -> `3 passed in 61.99s` |
