param(
    [switch]$WithAsr
)

$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$VenvDir = Join-Path $RepoRoot ".venv"
$VenvPython = Join-Path $VenvDir "Scripts\python.exe"

function Resolve-UvPath {
    $cmd = Get-Command uv -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $localUv = Join-Path $env:USERPROFILE ".local\bin\uv.exe"
    if (Test-Path $localUv) {
        return $localUv
    }
    return $null
}

$UvPath = Resolve-UvPath
$Extras = if ($WithAsr) { ".[dev,asr]" } else { ".[dev]" }

Write-Host "[bootstrap] Repo: $RepoRoot"
Write-Host "[bootstrap] Extras: $Extras"

if (-not (Test-Path $VenvPython)) {
    if ($UvPath) {
        Write-Host "[bootstrap] Criando .venv com uv ($UvPath)..."
        & $UvPath venv $VenvDir --python 3.12
        if ($LASTEXITCODE -ne 0) {
            & $UvPath venv $VenvDir
        }
    } else {
        Write-Host "[bootstrap] uv nao encontrado; criando .venv com python -m venv..."
        & python -m venv $VenvDir
    }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $VenvPython)) {
        throw "Falha ao criar ambiente virtual em $VenvDir"
    }
} else {
    Write-Host "[bootstrap] .venv ja existe; reutilizando."
}

Push-Location $RepoRoot
try {
    if ($UvPath) {
        Write-Host "[bootstrap] Instalando dependencias com uv pip install -e `"$Extras`"..."
        & $UvPath pip install --python $VenvPython -e $Extras
        if ($LASTEXITCODE -ne 0) {
            throw "Falha ao instalar dependencias via uv."
        }
    } else {
        Write-Host "[bootstrap] Instalando dependencias com pip install -e `"$Extras`"..."
        & $VenvPython -m pip install --upgrade pip
        & $VenvPython -m pip install -e $Extras
        if ($LASTEXITCODE -ne 0) {
            throw "Falha ao instalar dependencias via pip."
        }
    }
} finally {
    Pop-Location
}

Write-Host "[bootstrap] Concluido com sucesso. Nenhum modelo pesado foi baixado."
exit 0
