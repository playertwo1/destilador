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

    Write-Host "[run] Iniciando Destilador API em http://${BindHost}:${Port}..."
    & $VenvPython -m uvicorn services.api.app:app --host $BindHost --port $Port
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
