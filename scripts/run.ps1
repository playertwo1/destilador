param(
    [string]$BindHost = $(if ($env:DESTILADOR_HOST) { $env:DESTILADOR_HOST } else { "127.0.0.1" }),
    [int]$Port = $(if ($env:DESTILADOR_PORT) { [int]$env:DESTILADOR_PORT } else { 8765 }),
    [switch]$CheckOnly
)

$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$VenvPython = Join-Path $RepoRoot ".venv\Scripts\python.exe"

if (-not (Test-Path $VenvPython)) {
    throw "Ambiente .venv nao encontrado em $VenvPython. Execute scripts/bootstrap.ps1 primeiro."
}

Push-Location $RepoRoot
try {
    if ($CheckOnly) {
        $CheckCode = "from fastapi.testclient import TestClient; from services.api.app import app; r = TestClient(app).get('/v1/health'); assert r.status_code == 200, r.status_code; print(r.json())"
        & $VenvPython -c $CheckCode
        if ($LASTEXITCODE -ne 0) {
            throw "Falha no smoke test da API."
        }
        & $VenvPython -m services.worker.main --check
        if ($LASTEXITCODE -ne 0) {
            throw "Falha no smoke test do worker."
        }
        exit 0
    }

    if (-not $env:DESTILADOR_BOOTSTRAP_TOKEN) {
        $TokenBytes = New-Object byte[] 32
        $Rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            $Rng.GetBytes($TokenBytes)
        } finally {
            $Rng.Dispose()
        }
        $env:DESTILADOR_BOOTSTRAP_TOKEN = [Convert]::ToBase64String($TokenBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        $TokenDir = Join-Path $env:LOCALAPPDATA "Destilador"
        if (-not (Test-Path $TokenDir)) {
            New-Item -ItemType Directory -Path $TokenDir -Force | Out-Null
        }
        $TokenFile = Join-Path $TokenDir "bootstrap.token"
        [System.IO.File]::WriteAllText($TokenFile, $env:DESTILADOR_BOOTSTRAP_TOKEN, [System.Text.UTF8Encoding]::new($false))
        $CurrentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        & icacls $TokenFile /inheritance:r /grant:r "${CurrentUser}:(R,W)" | Out-Null
        Write-Host "[run] DESTILADOR_BOOTSTRAP_TOKEN efemero gerado e salvo em: $TokenFile"
    }

    Write-Host "[run] Iniciando Destilador API em http://${BindHost}:${Port} (sem access log) e worker em paralelo..."
    $WorkerProc = $null
    $ApiProc = $null
    $ExitCode = 0
    try {
        $WorkerProc = Start-Process -FilePath $VenvPython `
            -ArgumentList @("-m", "services.worker.main") `
            -WorkingDirectory $RepoRoot `
            -NoNewWindow -PassThru
        $ApiProc = Start-Process -FilePath $VenvPython `
            -ArgumentList @("-m", "uvicorn", "services.api.app:app", "--host", $BindHost, "--port", "$Port", "--no-access-log") `
            -WorkingDirectory $RepoRoot `
            -NoNewWindow -PassThru

        while (-not $ApiProc.HasExited -and -not $WorkerProc.HasExited) {
            Start-Sleep -Milliseconds 300
        }
        if ($ApiProc.HasExited) {
            $ExitCode = $ApiProc.ExitCode
        } elseif ($WorkerProc.HasExited) {
            $ExitCode = $WorkerProc.ExitCode
        }
    } finally {
        if ($WorkerProc -and -not $WorkerProc.HasExited) {
            Stop-Process -Id $WorkerProc.Id -Force -ErrorAction SilentlyContinue
        }
        if ($ApiProc -and -not $ApiProc.HasExited) {
            Stop-Process -Id $ApiProc.Id -Force -ErrorAction SilentlyContinue
        }
    }
    exit $ExitCode
} finally {
    Pop-Location
}
