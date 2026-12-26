param(
    [switch]$SkipFlutterBuild,
    [string]$Version = "",
    [string]$OutDir = "",
    [string]$FlutterBin = ""
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$FlutterPath = if (-not [string]::IsNullOrWhiteSpace($FlutterBin)) {
    $FlutterBin
} elseif (-not [string]::IsNullOrWhiteSpace($env:FLUTTER_BIN)) {
    $env:FLUTTER_BIN
} else {
    $flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($flutterCmd) { $flutterCmd.Source } else { "" }
}
$ClientDir = Join-Path $RepoRoot "apps\client"

if (-not $Version) {
    $VersionFile = Join-Path $RepoRoot "packages\domain\version.py"
    if (-not (Test-Path $VersionFile)) {
        throw "Nao foi possivel ler packages/domain/version.py"
    }
    $VersionContent = Get-Content -Path $VersionFile -Raw -Encoding UTF8
    if ($VersionContent -match 'APP_VERSION\s*=\s*"([^"]+)"') {
        $Version = $Matches[1]
    } else {
        throw "APP_VERSION nao encontrado em packages/domain/version.py"
    }
}

if (-not $OutDir) {
    $OutDir = Join-Path $RepoRoot "dist\windows"
}

$OutDirResolved = [System.IO.Path]::GetFullPath($OutDir)
$BundleName = "destilador-$Version-windows-x64"
$BundleDir = Join-Path $OutDirResolved $BundleName
$ZipPath = Join-Path $OutDirResolved "$BundleName.zip"
$SumsPath = Join-Path $OutDirResolved "SHA256SUMS.txt"
$ManifestPath = Join-Path $OutDirResolved "manifest.json"

New-Item -ItemType Directory -Path $OutDirResolved -Force | Out-Null

$FlutterIncluded = $false
if (-not $SkipFlutterBuild) {
    if (-not (Test-Path $FlutterPath)) {
        throw "Flutter 3.47.9 nao encontrado em $FlutterPath. Nao instale outro SDK; verifique o ambiente."
    }
    Write-Host "[package_windows] Compilando cliente Flutter Windows (release)..."
    Push-Location $ClientDir
    try {
        & $FlutterPath build windows --release
        if ($LASTEXITCODE -ne 0) {
            throw @"
Falha ao compilar 'flutter build windows --release'.
Causa comum: Visual Studio Build Tools / Desktop development with C++ (MSVC) ausente.
Para compilar o cliente nativo Windows, instale a carga de trabalho:
  Visual Studio 2022 Build Tools -> 'Desenvolvimento para desktop com C++' (MSVC + Windows 10/11 SDK + CMake).
Para empacotar apenas o backend/scripts em CI sem MSVC, use: -SkipFlutterBuild.
"@
        }
    } finally {
        Pop-Location
    }

    $ReleaseDir = Join-Path $ClientDir "build\windows\x64\runner\Release"
    if (-not (Test-Path $ReleaseDir)) {
        throw "Build concluido sem diretorio esperado: $ReleaseDir"
    }
    $FlutterIncluded = $true
}

# Limpa bundle/zip anteriores no OutDir alvo (nunca toca em %LOCALAPPDATA%\Destilador\data)
if (Test-Path $BundleDir) {
    Remove-Item -Path $BundleDir -Recurse -Force
}
if (Test-Path $ZipPath) {
    Remove-Item -Path $ZipPath -Force
}

New-Item -ItemType Directory -Path $BundleDir -Force | Out-Null

function Copy-CleanTree {
    param(
        [string]$Source,
        [string]$Destination
    )
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $Items = Get-ChildItem -Path $Source -Recurse -Force | Where-Object {
        $_.FullName -notmatch '([\\/])(__pycache__|\.pytest_cache|\.ruff_cache)([\\/]|$)' -and
        $_.Extension -notin @('.pyc', '.pyo')
    }
    foreach ($Item in $Items) {
        $Rel = $Item.FullName.Substring($Source.Length).TrimStart('\', '/')
        $Target = Join-Path $Destination $Rel
        if ($Item.PSIsContainer) {
            if (-not (Test-Path $Target)) {
                New-Item -ItemType Directory -Path $Target -Force | Out-Null
            }
        } else {
            $Parent = Split-Path -Path $Target -Parent
            if (-not (Test-Path $Parent)) {
                New-Item -ItemType Directory -Path $Parent -Force | Out-Null
            }
            Copy-Item -Path $Item.FullName -Destination $Target -Force
        }
    }
}

# Copia backend e contratos
Copy-CleanTree -Source (Join-Path $RepoRoot "services") -Destination (Join-Path $BundleDir "services")
Copy-CleanTree -Source (Join-Path $RepoRoot "packages") -Destination (Join-Path $BundleDir "packages")
Copy-Item -Path (Join-Path $RepoRoot "pyproject.toml") -Destination (Join-Path $BundleDir "pyproject.toml") -Force
Copy-Item -Path (Join-Path $RepoRoot ".env.example") -Destination (Join-Path $BundleDir ".env.example") -Force

# Copia scripts operacionais
$ScriptsDest = Join-Path $BundleDir "scripts"
New-Item -ItemType Directory -Path $ScriptsDest -Force | Out-Null
foreach ($ScriptName in @("bootstrap.ps1", "run.ps1", "doctor.ps1", "upgrade_rollback.ps1")) {
    $SrcScript = Join-Path $RepoRoot "scripts\$ScriptName"
    if (Test-Path $SrcScript) {
        Copy-Item -Path $SrcScript -Destination (Join-Path $ScriptsDest $ScriptName) -Force
    }
}

# Copia cliente Flutter buildado se disponivel
if ($FlutterIncluded) {
    $ReleaseDir = Join-Path $ClientDir "build\windows\x64\runner\Release"
    Copy-CleanTree -Source $ReleaseDir -Destination (Join-Path $BundleDir "client")
}

# INSTALL_README.txt (CPU sem admin, preservacao de dados)
$ReadmeContent = @"
Destilador $Version - Bundle Windows x64 (CPU, sem privilegios administrativos)
================================================================================

1. Instalacao limpa (sem Admin):
   - Extraia este pacote em uma pasta gravavel pelo usuario (ex.: %LOCALAPPDATA%\Programs\Destilador).
   - Execute: powershell -ExecutionPolicy Bypass -File scripts\bootstrap.ps1
   - Opcional (ASR local faster-whisper CPU): scripts\bootstrap.ps1 -WithAsr
   - Verifique o ambiente: powershell -ExecutionPolicy Bypass -File scripts\doctor.ps1
   - Inicie API + Worker local: powershell -ExecutionPolicy Bypass -File scripts\run.ps1

2. Preservacao de dados do usuario:
   - Banco SQLite, blobs e backups ficam em: %LOCALAPPDATA%\Destilador\data
   - Upgrades e desinstalacao PRESERVAM %LOCALAPPDATA%\Destilador\data por padrao.

3. Upgrade e Rollback seguro:
   - Upgrade (cria backup consistente antes de migrar):
     powershell -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action upgrade
   - Rollback (restaura backup validando SHA-256 e integrity_check):
     powershell -ExecutionPolicy Bypass -File scripts\upgrade_rollback.ps1 -Action rollback

4. Integridade do pacote:
   - Confira os hashes em SHA256SUMS.txt com: Get-FileHash -Algorithm SHA256 <arquivo>
"@
[System.IO.File]::WriteAllText((Join-Path $BundleDir "INSTALL_README.txt"), $ReadmeContent, [System.Text.UTF8Encoding]::new($false))

# Cria ZIP portavel 100% reproduzivel via zipfile (ordem POSIX + timestamp fixo)
$VenvPython = Join-Path $RepoRoot ".venv\Scripts\python.exe"
$PyCmd = if (Test-Path $VenvPython) { $VenvPython } else { "python" }
$ZipScript = @'
import sys
import zipfile
from pathlib import Path

bundle_dir = Path(sys.argv[1])
zip_path = Path(sys.argv[2])
bundle_name = sys.argv[3]

files = sorted(
    (p for p in bundle_dir.rglob("*") if p.is_file()),
    key=lambda p: p.relative_to(bundle_dir).as_posix(),
)

with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for file_path in files:
        rel_posix = file_path.relative_to(bundle_dir).as_posix()
        arcname = f"{bundle_name}/{rel_posix}"
        zi = zipfile.ZipInfo(arcname, date_time=(2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = 0o644 << 16
        zf.writestr(zi, file_path.read_bytes())
'@
$ZipScript | & $PyCmd - $BundleDir $ZipPath $BundleName
if ($LASTEXITCODE -ne 0) {
    throw "Falha ao gerar ZIP reproduzivel em $ZipPath (exit $LASTEXITCODE)."
}

# Calcula hashes de todos os arquivos do bundle + ZIP (ordem deterministica)
$BundleFiles = Get-ChildItem -Path $BundleDir -Recurse -File | Sort-Object { $_.FullName.Substring($BundleDir.Length).Replace('\', '/') }
$ManifestFiles = [System.Collections.Generic.List[hashtable]]::new()
$SumsLines = [System.Collections.Generic.List[string]]::new()

$ZipHash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$ZipSize = (Get-Item -Path $ZipPath).Length
$SumsLines.Add("$ZipHash  $BundleName.zip")

foreach ($File in $BundleFiles) {
    $RelPath = $File.FullName.Substring($BundleDir.Length).TrimStart('\', '/').Replace('\', '/')
    $Hash = (Get-FileHash -Path $File.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $SumsLines.Add("$Hash  $BundleName/$RelPath")
    $ManifestFiles.Add([ordered]@{
        path       = $RelPath
        size_bytes = [int64]$File.Length
        sha256     = $Hash
    })
}

# Escreve SHA256SUMS.txt (LF deterministico)
[System.IO.File]::WriteAllText($SumsPath, (($SumsLines -join "`n") + "`n"), [System.Text.UTF8Encoding]::new($false))

# Escreve manifest.json reproduzivel (sem segredos nem caminhos absolutos da maquina)
$Manifest = [ordered]@{
    app_version        = $Version
    platform           = "windows"
    arch               = "x64"
    profile            = "cpu"
    requires_admin     = $false
    flutter_included   = $FlutterIncluded
    preserves_data_dir = "%LOCALAPPDATA%\Destilador\data"
    bundle_dir         = $BundleName
    zip_file           = "$BundleName.zip"
    zip_size_bytes     = [int64]$ZipSize
    zip_sha256         = $ZipHash
    file_count         = $ManifestFiles.Count
    files              = $ManifestFiles
}
[System.IO.File]::WriteAllText($ManifestPath, ($Manifest | ConvertTo-Json -Depth 6), [System.Text.UTF8Encoding]::new($false))

Write-Host "[package_windows] Bundle gerado em: $BundleDir"
Write-Host "[package_windows] ZIP: $ZipPath ($ZipSize bytes, sha256=$ZipHash)"
Write-Host "[package_windows] SHA256SUMS: $SumsPath"
Write-Host "[package_windows] Manifest: $ManifestPath"
exit 0
