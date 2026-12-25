$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$VenvPython = Join-Path $RepoRoot ".venv\Scripts\python.exe"
$FlutterPath = "C:\Users\notefael\tools\flutter\bin\flutter.bat"
$Failures = 0

function Report-Check {
    param(
        [string]$Name,
        [string]$Status,
        [string]$Detail
    )
    Write-Host ("[{0}] {1}: {2}" -f $Status, $Name, $Detail)
}

# 1. Python 3.11+
$PyCmd = if (Test-Path $VenvPython) { $VenvPython } else { "python" }
try {
    $PyVerOutput = & $PyCmd -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}')" 2>$null
    $PyOk = & $PyCmd -c "import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)" 2>$null
    if ($LASTEXITCODE -eq 0) {
        Report-Check -Name "Python" -Status "OK" -Detail "$PyVerOutput ($PyCmd)"
    } else {
        Report-Check -Name "Python" -Status "FAIL" -Detail "Versao $PyVerOutput < 3.11"
        $Failures++
    }
} catch {
    Report-Check -Name "Python" -Status "FAIL" -Detail "Nao encontrado"
    $Failures++
}

# 2. .venv
if (Test-Path $VenvPython) {
    Report-Check -Name ".venv" -Status "OK" -Detail $VenvPython
} else {
    Report-Check -Name ".venv" -Status "FAIL" -Detail "Ausente (execute scripts/bootstrap.ps1)"
    $Failures++
}

# 3. ffmpeg / ffprobe
foreach ($tool in @("ffmpeg", "ffprobe")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) {
        Report-Check -Name $tool -Status "OK" -Detail $cmd.Source
    } else {
        Report-Check -Name $tool -Status "FAIL" -Detail "Nao encontrado no PATH"
        $Failures++
    }
}

# 4. SQLite + FTS5
if (Test-Path $VenvPython) {
    $FtsOut = & $VenvPython -c "import sqlite3; c=sqlite3.connect(':memory:'); c.execute('CREATE VIRTUAL TABLE t USING fts5(x)'); print(sqlite3.sqlite_version); c.close()" 2>$null
    if ($LASTEXITCODE -eq 0) {
        Report-Check -Name "SQLite+FTS5" -Status "OK" -Detail "SQLite $FtsOut com FTS5"
    } else {
        Report-Check -Name "SQLite+FTS5" -Status "FAIL" -Detail "FTS5 indisponivel"
        $Failures++
    }
} else {
    Report-Check -Name "SQLite+FTS5" -Status "FAIL" -Detail ".venv ausente"
    $Failures++
}

# 5. Espaco em disco
try {
    $DriveRoot = [System.IO.Path]::GetPathRoot($RepoRoot.Path)
    $DriveName = $DriveRoot.TrimEnd('\').TrimEnd(':')
    $PSDrive = Get-PSDrive -Name $DriveName -ErrorAction Stop
    $FreeGB = [math]::Round($PSDrive.Free / 1GB, 2)
    if ($FreeGB -ge 2) {
        Report-Check -Name "Disco ($DriveRoot)" -Status "OK" -Detail "${FreeGB} GB livres"
    } else {
        Report-Check -Name "Disco ($DriveRoot)" -Status "FAIL" -Detail "Pouco espaco livre: ${FreeGB} GB"
        $Failures++
    }
} catch {
    Report-Check -Name "Disco" -Status "WARN" -Detail "Nao foi possivel verificar espaco livre"
}

# 6. faster-whisper (opcional)
if (Test-Path $VenvPython) {
    $AsrStatus = & $VenvPython -c "import importlib.util; print('OK' if importlib.util.find_spec('faster_whisper') else 'MISSING')" 2>$null
    if ($AsrStatus -eq "OK") {
        Report-Check -Name "faster-whisper" -Status "OK" -Detail "Instalado (opcional)"
    } else {
        Report-Check -Name "faster-whisper" -Status "WARN" -Detail "Nao instalado (opcional; use bootstrap.ps1 -WithAsr)"
    }
}

# 7. ollama (opcional, nao falha se ausente)
$OllamaCmd = Get-Command ollama -ErrorAction SilentlyContinue
if ($OllamaCmd) {
    Report-Check -Name "ollama" -Status "OK" -Detail $OllamaCmd.Source
} else {
    Report-Check -Name "ollama" -Status "WARN" -Detail "Nao instalado (opcional)"
}

# 8. Flutter 3.47.9 fixado
if (Test-Path $FlutterPath) {
    Report-Check -Name "Flutter" -Status "OK" -Detail $FlutterPath
} else {
    Report-Check -Name "Flutter" -Status "WARN" -Detail "Ausente em $FlutterPath"
}

if ($Failures -gt 0) {
    Write-Host "[doctor] Falhou com $Failures erro(s) obrigatorio(s)."
    exit 1
}

Write-Host "[doctor] Pre-requisitos minimos OK."
exit 0
