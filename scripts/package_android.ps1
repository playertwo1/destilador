param(
    [ValidateSet("debug", "release")]
    [string]$Mode = "debug",
    [string]$OutDir = "dist/android",
    [string]$FlutterBin = "",
    [switch]$CheckOnly
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$ClientDir = Join-Path $RepoRoot "apps\client"
$AndroidDir = Join-Path $ClientDir "android"
$ManifestPath = Join-Path $AndroidDir "app\src\main\AndroidManifest.xml"
$PubspecPath = Join-Path $ClientDir "pubspec.yaml"
$FlutterBat = if (-not [string]::IsNullOrWhiteSpace($FlutterBin)) {
    $FlutterBin
} elseif (-not [string]::IsNullOrWhiteSpace($env:FLUTTER_BIN)) {
    $env:FLUTTER_BIN
} else {
    $flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($flutterCmd) { $flutterCmd.Source } else { "" }
}
$ExpectedFlutterVersion = "3.47.9"

function Get-AppVersion {
    param([string]$Path)
    $DomainVersionPath = Join-Path $RepoRoot "packages\domain\version.py"
    if (Test-Path $DomainVersionPath) {
        $DomainContent = Get-Content -Path $DomainVersionPath -Raw -Encoding UTF8
        if ($DomainContent -match 'APP_VERSION\s*=\s*"([^"]+)"') {
            return $Matches[1]
        }
    }
    if (-not (Test-Path $Path)) {
        return "0.1.0"
    }
    $match = Select-String -Path $Path -Pattern '^\s*version:\s*([^\s+#]+)' | Select-Object -First 1
    if ($match -and $match.Matches.Count -gt 0) {
        return $match.Matches[0].Groups[1].Value
    }
    return "0.1.0"
}

function Test-NoKeystoresInRepo {
    param([string]$Root)
    $patterns = @("*.jks", "*.keystore", "key.properties")
    $found = @()
    foreach ($pattern in $patterns) {
        $hits = Get-ChildItem -Path $Root -Recurse -Filter $pattern -File -ErrorAction SilentlyContinue |
            Where-Object {
                $_.FullName -notmatch '\\\.git\\' -and
                $_.FullName -notmatch '\\\.venv\\' -and
                $_.FullName -notmatch '\\\.dart_tool\\' -and
                $_.FullName -notmatch '\\build\\'
            }
        if ($hits) {
            $found += $hits
        }
    }
    return $found
}

function Write-CheckLine {
    param(
        [string]$Name,
        [string]$Status,
        [string]$Detail
    )
    Write-Host ("[{0}] {1}: {2}" -f $Status, $Name, $Detail)
}

function Find-KeytoolPath {
    $cmd = Get-Command keytool -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    if ($env:JAVA_HOME) {
        $candidate = Join-Path $env:JAVA_HOME "bin\keytool.exe"
        if (Test-Path $candidate) {
            return $candidate
        }
    }
    $javaCmd = Get-Command java -ErrorAction SilentlyContinue
    if ($javaCmd) {
        $candidate = Join-Path (Split-Path -Parent $javaCmd.Source) "keytool.exe"
        if (Test-Path $candidate) {
            return $candidate
        }
    }
    return $null
}

function Find-ApkSignerPath {
    $cmd = Get-Command apksigner -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $sdk = $env:ANDROID_HOME
    if ([string]::IsNullOrWhiteSpace($sdk)) {
        $sdk = $env:ANDROID_SDK_ROOT
    }
    if ([string]::IsNullOrWhiteSpace($sdk)) {
        $defaultSdk = Join-Path $env:LOCALAPPDATA "Android\Sdk"
        if (Test-Path $defaultSdk) {
            $sdk = $defaultSdk
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($sdk)) {
        $buildTools = Join-Path $sdk "build-tools"
        if (Test-Path $buildTools) {
            $candidates = Get-ChildItem -Path $buildTools -Directory |
                Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName "apksigner.bat" } |
                Where-Object { Test-Path $_ }
            if ($candidates) {
                return ($candidates | Select-Object -First 1)
            }
        }
    }
    return $null
}

function Test-ReleaseSigningConfig {
    param([string]$Root)
    $requiredVars = @(
        "DESTILADOR_ANDROID_KEYSTORE",
        "DESTILADOR_ANDROID_KEYSTORE_PASSWORD",
        "DESTILADOR_ANDROID_KEY_ALIAS",
        "DESTILADOR_ANDROID_KEY_PASSWORD"
    )
    $missing = @()
    foreach ($varName in $requiredVars) {
        $val = [Environment]::GetEnvironmentVariable($varName)
        if ([string]::IsNullOrWhiteSpace($val)) {
            $missing += $varName
        }
    }
    if ($missing.Count -gt 0) {
        Write-Host ("[BLOQUEIO §15] Build release abortado: variaveis de assinatura ausentes ({0})." -f ($missing -join ", "))
        Write-Host "Build sem assinatura de producao NAO pode ser rotulado como release. Use -Mode debug para smoke test."
        exit 2
    }

    $ksPathRaw = [Environment]::GetEnvironmentVariable("DESTILADOR_ANDROID_KEYSTORE")
    if (-not (Test-Path -Path $ksPathRaw -PathType Leaf)) {
        Write-Host "[BLOQUEIO §15] Build release abortado: arquivo keystore nao encontrado em DESTILADOR_ANDROID_KEYSTORE."
        Write-Host "Build sem assinatura de producao NAO pode ser rotulado como release. Use -Mode debug para smoke test."
        exit 2
    }

    $ksResolved = (Resolve-Path -Path $ksPathRaw).Path
    $repoPrefix = $Root.TrimEnd('\') + '\'
    if ($ksResolved.StartsWith($repoPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "[BLOQUEIO §15] Build release abortado: o arquivo keystore deve ficar FORA do repositorio Git."
        exit 2
    }

    $keytoolPath = Find-KeytoolPath
    if (-not $keytoolPath) {
        Write-Host "[BLOQUEIO §15] Build release abortado: keytool nao encontrado para validar o keystore."
        exit 2
    }

    $storePass = [Environment]::GetEnvironmentVariable("DESTILADOR_ANDROID_KEYSTORE_PASSWORD")
    $keyAlias = [Environment]::GetEnvironmentVariable("DESTILADOR_ANDROID_KEY_ALIAS")
    $keytoolOut = & $keytoolPath -list -keystore $ksResolved -storepass $storePass -alias $keyAlias 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[BLOQUEIO §15] Build release abortado: keystore invalido, corrompido ou senha/alias incorretos."
        if ($keytoolOut) {
            Write-Host $keytoolOut.Trim()
        }
        exit 2
    }

    return $ksResolved
}

function Run-PreflightChecks {
    $failures = 0

    # 1. Flutter 3.47.9 fixado
    if (Test-Path $FlutterBat) {
        $verOutput = (& $FlutterBat --version 2>&1 | Out-String)
        if ($verOutput -match [regex]::Escape($ExpectedFlutterVersion)) {
            Write-CheckLine -Name "Flutter" -Status "OK" -Detail "$ExpectedFlutterVersion em $FlutterBat"
        } else {
            Write-CheckLine -Name "Flutter" -Status "WARN" -Detail "Encontrado em $FlutterBat, mas versao esperada $ExpectedFlutterVersion nao confirmada"
        }
    } else {
        Write-CheckLine -Name "Flutter" -Status "FAIL" -Detail "Ausente em $FlutterBat"
        $failures++
    }

    # 2. Android SDK
    $androidSdk = $env:ANDROID_HOME
    if ([string]::IsNullOrWhiteSpace($androidSdk)) {
        $androidSdk = $env:ANDROID_SDK_ROOT
    }
    if ([string]::IsNullOrWhiteSpace($androidSdk)) {
        $defaultSdk = Join-Path $env:LOCALAPPDATA "Android\Sdk"
        if (Test-Path $defaultSdk) {
            $androidSdk = $defaultSdk
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($androidSdk) -and (Test-Path $androidSdk)) {
        Write-CheckLine -Name "Android SDK" -Status "OK" -Detail $androidSdk
    } else {
        Write-CheckLine -Name "Android SDK" -Status "WARN" -Detail "Nao encontrado (ANDROID_HOME / ANDROID_SDK_ROOT / %LOCALAPPDATA%\Android\Sdk)"
        $failures++
    }

    # 3. Java / Gradle wrapper
    $javaCmd = Get-Command java -ErrorAction SilentlyContinue
    if ($javaCmd) {
        Write-CheckLine -Name "Java" -Status "OK" -Detail $javaCmd.Source
    } elseif ($env:JAVA_HOME -and (Test-Path (Join-Path $env:JAVA_HOME "bin\java.exe"))) {
        Write-CheckLine -Name "Java" -Status "OK" -Detail (Join-Path $env:JAVA_HOME "bin\java.exe")
    } else {
        Write-CheckLine -Name "Java" -Status "WARN" -Detail "java nao encontrado no PATH nem JAVA_HOME"
        $failures++
    }

    $gradleWrapperProps = Join-Path $AndroidDir "gradle\wrapper\gradle-wrapper.properties"
    if (Test-Path $gradleWrapperProps) {
        Write-CheckLine -Name "Gradle Wrapper Properties" -Status "OK" -Detail $gradleWrapperProps
    } else {
        Write-CheckLine -Name "Gradle Wrapper Properties" -Status "FAIL" -Detail "Ausente em $gradleWrapperProps"
        $failures++
    }

    # 4. AndroidManifest.xml com permissao INTERNET
    if (Test-Path $ManifestPath) {
        $manifestText = Get-Content -Path $ManifestPath -Raw
        if ($manifestText -match 'android\.permission\.INTERNET') {
            Write-CheckLine -Name "AndroidManifest INTERNET" -Status "OK" -Detail "Permissao android.permission.INTERNET presente"
        } else {
            Write-CheckLine -Name "AndroidManifest INTERNET" -Status "FAIL" -Detail "Permissao android.permission.INTERNET ausente"
            $failures++
        }
    } else {
        Write-CheckLine -Name "AndroidManifest.xml" -Status "FAIL" -Detail "Nao encontrado em $ManifestPath"
        $failures++
    }

    # 5. Ausencia de keystores/credenciais no repositorio
    $leakedKeystores = Test-NoKeystoresInRepo -Root $RepoRoot
    if ($leakedKeystores.Count -eq 0) {
        Write-CheckLine -Name "Seguranca Keystores" -Status "OK" -Detail "Nenhum .jks, .keystore ou key.properties encontrado no repo"
    } else {
        $names = ($leakedKeystores | ForEach-Object { $_.FullName }) -join "; "
        Write-CheckLine -Name "Seguranca Keystores" -Status "FAIL" -Detail "Arquivo(s) sensivel(is) no repo: $names"
        $failures++
    }

    return $failures
}

# Regra §15: validar assinatura antes de qualquer acao em -Mode release
if ($Mode -eq "release") {
    $null = Test-ReleaseSigningConfig -Root $RepoRoot
}

$checkFailures = Run-PreflightChecks

if ($checkFailures -gt 0) {
    if ($CheckOnly) {
        Write-Host "[package_android] CheckOnly concluido com $checkFailures pendencia(s)."
    } else {
        Write-Host "[package_android] ERRO: preflight falhou com $checkFailures pendencia(s). Corrija antes de empacotar."
    }
    exit 1
}

if ($CheckOnly) {
    Write-Host "[package_android] CheckOnly concluido: pre-requisitos OK."
    exit 0
}

if (-not (Test-Path $FlutterBat)) {
    Write-Host "[package_android] ERRO: Flutter 3.47.9 ausente em $FlutterBat."
    exit 1
}

$Version = Get-AppVersion -Path $PubspecPath
$ResolvedOutDir = if ([System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir
} else {
    Join-Path $RepoRoot $OutDir
}
New-Item -ItemType Directory -Force -Path $ResolvedOutDir | Out-Null

Push-Location $ClientDir
try {
    if ($Mode -eq "debug") {
        Write-Host "[package_android] Gerando APK debug-smoke (NAO e build release)..."
        & $FlutterBat build apk --debug
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[package_android] Falha ao executar flutter build apk --debug (exit $LASTEXITCODE)."
            exit $LASTEXITCODE
        }
        $BuiltApk = Join-Path $ClientDir "build\app\outputs\flutter-apk\app-debug.apk"
        $TargetName = "destilador-$Version-android-debug-smoke.apk"
        $Label = "debug-smoke"
        $Signed = $false
    } else {
        Write-Host "[package_android] Gerando APK release assinado..."
        & $FlutterBat build apk --release
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[package_android] Falha ao executar flutter build apk --release (exit $LASTEXITCODE)."
            exit $LASTEXITCODE
        }
        $BuiltApk = Join-Path $ClientDir "build\app\outputs\flutter-apk\app-release.apk"
        $TargetName = "destilador-$Version-android-release.apk"
        $Label = "release"
        $Signed = $true
    }
} finally {
    Pop-Location
}

if (-not (Test-Path $BuiltApk)) {
    Write-Host "[package_android] ERRO: APK esperado nao encontrado em $BuiltApk."
    exit 1
}

$TargetApk = Join-Path $ResolvedOutDir $TargetName
Copy-Item -Path $BuiltApk -Destination $TargetApk -Force

if ($Mode -eq "release") {
    $apkSignerPath = Find-ApkSignerPath
    if (-not $apkSignerPath) {
        Write-Host "[BLOQUEIO §15] apksigner nao encontrado no Android SDK build-tools para validar o APK release."
        exit 2
    }
    $verifyOut = & $apkSignerPath verify --print-certs $TargetApk 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[BLOQUEIO §15] apksigner verify falhou para $TargetApk."
        if ($verifyOut) { Write-Host $verifyOut.Trim() }
        exit 2
    }
    if ($verifyOut -match 'Android Debug') {
        Write-Host "[BLOQUEIO §15] APK assinado com certificado Android Debug recusado em -Mode release."
        exit 2
    }
}

$Hash = (Get-FileHash -Path $TargetApk -Algorithm SHA256).Hash.ToLowerInvariant()
$FileInfo = Get-Item -Path $TargetApk

$ShaSumsPath = Join-Path $ResolvedOutDir "SHA256SUMS.txt"
[System.IO.File]::WriteAllText($ShaSumsPath, "$Hash  $TargetName`n", [System.Text.UTF8Encoding]::new($false))

$ManifestObj = [ordered]@{
    name = "destilador-android"
    version = $Version
    mode = $Mode
    label = $Label
    signed = $Signed
    artifact = $TargetName
    bytes = $FileInfo.Length
    sha256 = $Hash
    flutter_version_expected = $ExpectedFlutterVersion
    built_at_utc = (Get-Date).ToUniversalTime().ToString("o")
}
$ManifestOutPath = Join-Path $ResolvedOutDir "manifest.json"
[System.IO.File]::WriteAllText($ManifestOutPath, (($ManifestObj | ConvertTo-Json -Depth 4) + "`n"), [System.Text.UTF8Encoding]::new($false))

Write-Host "[package_android] Artefato gerado: $TargetApk"
Write-Host "[package_android] Rotulo: $Label (signed=$Signed)"
Write-Host "[package_android] SHA256: $Hash"
Write-Host "[package_android] Manifest: $ManifestOutPath"
exit 0
