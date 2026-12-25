param(
    [switch]$Json,
    [string]$DataDir = $(if ($env:DESTILADOR_DATA_DIR) { $env:DESTILADOR_DATA_DIR } else { Join-Path $env:LOCALAPPDATA "Destilador\data" }),
    [string]$ApiHost = $(if ($env:DESTILADOR_HOST) { $env:DESTILADOR_HOST } else { "127.0.0.1" }),
    [int]$ApiPort = $(if ($env:DESTILADOR_PORT) { [int]$env:DESTILADOR_PORT } else { 8765 })
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$VenvPython = Join-Path $RepoRoot ".venv\Scripts\python.exe"
$FlutterPath = "C:\Users\notefael\tools\flutter\bin\flutter.bat"
$Failures = 0
$Checks = [System.Collections.Generic.List[hashtable]]::new()

function Add-Check {
    param(
        [string]$Id,
        [string]$Name,
        [string]$Status,
        [string]$Detail,
        [bool]$Required = $false,
        [hashtable]$Meta = @{}
    )
    $entry = [ordered]@{
        id       = $Id
        name     = $Name
        status   = $Status
        required = $Required
        detail   = $Detail
    }
    foreach ($k in $Meta.Keys) {
        $entry[$k] = $Meta[$k]
    }
    $Checks.Add($entry)
    if ($Status -eq "FAIL" -and $Required) {
        $script:Failures++
    }
    if (-not $Json) {
        Write-Host ("[{0}] {1}: {2}" -f $Status, $Name, $Detail)
    }
}

# 0. App version (sem ler .env nem segredos)
$AppVersion = "unknown"
$VersionFile = Join-Path $RepoRoot "packages\domain\version.py"
if (Test-Path $VersionFile) {
    $VersionContent = Get-Content -Path $VersionFile -Raw -Encoding UTF8
    if ($VersionContent -match 'APP_VERSION\s*=\s*"([^"]+)"') {
        $AppVersion = $Matches[1]
    }
}

# 1. Python 3.11+
$PyCmd = if (Test-Path $VenvPython) { $VenvPython } else { "python" }
$PyVersion = $null
try {
    $PyVerOutput = & $PyCmd -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}')" 2>$null
    $null = & $PyCmd -c "import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)" 2>$null
    if ($LASTEXITCODE -eq 0 -and $PyVerOutput) {
        $PyVersion = "$PyVerOutput".Trim()
        Add-Check -Id "python" -Name "Python" -Status "OK" -Detail "$PyVersion ($PyCmd)" -Required $true -Meta @{ version = $PyVersion }
    } else {
        Add-Check -Id "python" -Name "Python" -Status "FAIL" -Detail "Versao $PyVerOutput < 3.11" -Required $true -Meta @{ version = "$PyVerOutput".Trim() }
    }
} catch {
    Add-Check -Id "python" -Name "Python" -Status "FAIL" -Detail "Nao encontrado" -Required $true
}

# 2. .venv
if (Test-Path $VenvPython) {
    Add-Check -Id "venv" -Name ".venv" -Status "OK" -Detail $VenvPython -Required $true
} else {
    Add-Check -Id "venv" -Name ".venv" -Status "FAIL" -Detail "Ausente (execute scripts/bootstrap.ps1)" -Required $true
}

# 3. ffmpeg / ffprobe
foreach ($tool in @("ffmpeg", "ffprobe")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) {
        Add-Check -Id $tool -Name $tool -Status "OK" -Detail $cmd.Source -Required $true
    } else {
        Add-Check -Id $tool -Name $tool -Status "FAIL" -Detail "Nao encontrado no PATH" -Required $true
    }
}

# 4. SQLite + FTS5
if (Test-Path $VenvPython) {
    $FtsOut = & $VenvPython -c "import sqlite3; c=sqlite3.connect(':memory:'); c.execute('CREATE VIRTUAL TABLE t USING fts5(x)'); print(sqlite3.sqlite_version); c.close()" 2>$null
    if ($LASTEXITCODE -eq 0 -and $FtsOut) {
        $SqliteVer = "$FtsOut".Trim()
        Add-Check -Id "sqlite_fts5" -Name "SQLite+FTS5" -Status "OK" -Detail "SQLite $SqliteVer com FTS5" -Required $true -Meta @{ version = $SqliteVer; fts5 = $true }
    } else {
        Add-Check -Id "sqlite_fts5" -Name "SQLite+FTS5" -Status "FAIL" -Detail "FTS5 indisponivel" -Required $true -Meta @{ fts5 = $false }
    }
} else {
    Add-Check -Id "sqlite_fts5" -Name "SQLite+FTS5" -Status "FAIL" -Detail ".venv ausente" -Required $true -Meta @{ fts5 = $false }
}

# 5. Espaco em disco
try {
    $DriveRoot = [System.IO.Path]::GetPathRoot($RepoRoot)
    $DriveName = $DriveRoot.TrimEnd('\').TrimEnd(':')
    $PSDrive = Get-PSDrive -Name $DriveName -ErrorAction Stop
    $FreeGB = [math]::Round($PSDrive.Free / 1GB, 2)
    if ($FreeGB -ge 2) {
        Add-Check -Id "disk" -Name "Disco ($DriveRoot)" -Status "OK" -Detail "${FreeGB} GB livres" -Required $true -Meta @{ free_gb = $FreeGB; drive = $DriveRoot }
    } else {
        Add-Check -Id "disk" -Name "Disco ($DriveRoot)" -Status "FAIL" -Detail "Pouco espaco livre: ${FreeGB} GB" -Required $true -Meta @{ free_gb = $FreeGB; drive = $DriveRoot }
    }
} catch {
    Add-Check -Id "disk" -Name "Disco" -Status "WARN" -Detail "Nao foi possivel verificar espaco livre" -Required $false
}

# 6. faster-whisper (opcional)
if (Test-Path $VenvPython) {
    $AsrStatus = & $VenvPython -c "import importlib.util; print('OK' if importlib.util.find_spec('faster_whisper') else 'MISSING')" 2>$null
    if ("$AsrStatus".Trim() -eq "OK") {
        Add-Check -Id "faster_whisper" -Name "faster-whisper" -Status "OK" -Detail "Instalado (opcional)" -Required $false -Meta @{ installed = $true }
    } else {
        Add-Check -Id "faster_whisper" -Name "faster-whisper" -Status "WARN" -Detail "Nao instalado (opcional; use bootstrap.ps1 -WithAsr)" -Required $false -Meta @{ installed = $false }
    }
} else {
    Add-Check -Id "faster_whisper" -Name "faster-whisper" -Status "WARN" -Detail ".venv ausente" -Required $false -Meta @{ installed = $false }
}

# 7. ollama (opcional)
$OllamaCmd = Get-Command ollama -ErrorAction SilentlyContinue
if ($OllamaCmd) {
    Add-Check -Id "ollama" -Name "ollama" -Status "OK" -Detail $OllamaCmd.Source -Required $false -Meta @{ installed = $true }
} else {
    Add-Check -Id "ollama" -Name "ollama" -Status "WARN" -Detail "Nao instalado (opcional)" -Required $false -Meta @{ installed = $false }
}

# 8. Flutter 3.47.9 fixado
if (Test-Path $FlutterPath) {
    Add-Check -Id "flutter" -Name "Flutter" -Status "OK" -Detail $FlutterPath -Required $false -Meta @{ path = $FlutterPath; installed = $true }
} else {
    Add-Check -Id "flutter" -Name "Flutter" -Status "WARN" -Detail "Ausente em $FlutterPath" -Required $false -Meta @{ path = $FlutterPath; installed = $false }
}

# 9. Permissao de escrita em %LOCALAPPDATA%\Destilador\data (sem admin)
$DataDirCreated = $false
try {
    if (-not (Test-Path $DataDir)) {
        New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
        $DataDirCreated = $true
    }
    $ProbeFile = Join-Path $DataDir (".doctor-write-probe-" + [guid]::NewGuid().ToString("N"))
    [System.IO.File]::WriteAllText($ProbeFile, "ok", [System.Text.UTF8Encoding]::new($false))
    Remove-Item -Path $ProbeFile -Force -ErrorAction SilentlyContinue
    Add-Check -Id "data_dir_writable" -Name "Permissao de dados" -Status "OK" -Detail "Gravavel sem admin: $DataDir" -Required $true -Meta @{ path = $DataDir; writable = $true }
} catch {
    Add-Check -Id "data_dir_writable" -Name "Permissao de dados" -Status "FAIL" -Detail "Sem permissao de escrita em $DataDir" -Required $true -Meta @{ path = $DataDir; writable = $false }
} finally {
    if ($DataDirCreated -and (Test-Path $DataDir)) {
        $remaining = Get-ChildItem -Path $DataDir -Force -ErrorAction SilentlyContinue
        if (-not $remaining) {
            Remove-Item -Path $DataDir -Force -ErrorAction SilentlyContinue
        }
    }
}

# 10. Status da API local (/v1/health) - nunca envia nem expoe tokens
$HealthUrl = "http://${ApiHost}:${ApiPort}/v1/health"
try {
    $Resp = Invoke-WebRequest -Uri $HealthUrl -Method Get -TimeoutSec 2 -UseBasicParsing -ErrorAction Stop
    if ($Resp.StatusCode -eq 200) {
        Add-Check -Id "api_health" -Name "API local" -Status "OK" -Detail "Respondendo em $HealthUrl" -Required $false -Meta @{ url = $HealthUrl; running = $true; status_code = [int]$Resp.StatusCode }
    } else {
        Add-Check -Id "api_health" -Name "API local" -Status "WARN" -Detail "Status HTTP $($Resp.StatusCode) em $HealthUrl" -Required $false -Meta @{ url = $HealthUrl; running = $true; status_code = [int]$Resp.StatusCode }
    }
} catch {
    Add-Check -Id "api_health" -Name "API local" -Status "WARN" -Detail "Nao esta rodando em $HealthUrl (opcional)" -Required $false -Meta @{ url = $HealthUrl; running = $false }
}

$OverallStatus = if ($Failures -eq 0) { "ok" } else { "fail" }

if ($Json) {
    $Report = [ordered]@{
        app_version = $AppVersion
        status      = $OverallStatus
        failures    = $Failures
        checks      = $Checks
    }
    $Report | ConvertTo-Json -Depth 6
} else {
    if ($Failures -gt 0) {
        Write-Host "[doctor] Falhou com $Failures erro(s) obrigatorio(s)."
    } else {
        Write-Host "[doctor] Pre-requisitos minimos OK."
    }
}

if ($Failures -gt 0) {
    exit 1
}
exit 0
