# PowerShell script for building Flutter Windows release and compiling Inno Setup installer
param(
    [string]$SupervisorPinHash = $env:ARA_SUPERVISOR_PIN_HASH,
    [string]$SupervisorPinSalt = $env:ARA_SUPERVISOR_PIN_SALT
)
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent $ScriptDir
Set-Location $ProjectRoot

# Extract version from pubspec.yaml
$Version = "1.0.0+1"
if (Test-Path "pubspec.yaml") {
    $VersionLine = Select-String -Path "pubspec.yaml" -Pattern "^version:\s*(.+)$" | Select-Object -First 1
    if ($VersionLine -and $VersionLine.Matches.Groups.Count -gt 1) {
        $Version = $VersionLine.Matches.Groups[1].Value.Trim()
    }
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Building ARA Assessment Windows Release & Installer" -ForegroundColor Cyan
Write-Host " Version: $Version" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# Ensure .env is set to production mode before building release installer
if (Test-Path ".env") {
    $EnvContent = Get-Content ".env" -Raw
    $EnvContent = $EnvContent -replace "(?m)^APP_ENV\s*=.*$", "APP_ENV=production"
    $EnvContent = $EnvContent -replace "(?m)^APP_MODE\s*=.*$", "APP_MODE=production"
    $EnvContent = $EnvContent -replace "(?m)^DEV_MODE\s*=.*$", "DEV_MODE=false"
    $EnvContent = $EnvContent -replace "(?m)^PRODUCTION_URL\s*=.*$", "PRODUCTION_URL=https://ara-assessment.com/assess"
    Set-Content -Path ".env" -Value $EnvContent -NoNewline
    Write-Host "==> Verified .env is set to APP_ENV=production & APP_MODE=production" -ForegroundColor Green
}

Write-Host "==> Running Flutter build windows (release)..." -ForegroundColor Yellow
Remove-Item -Force "build\windows\x64\runner\Debug\flutter_windows.dll" -ErrorAction SilentlyContinue
$FlutterBuildArgs = @("flutter", "build", "windows", "--release")
if (-not [string]::IsNullOrWhiteSpace($SupervisorPinHash)) {
    $FlutterBuildArgs += "--dart-define=ARA_SUPERVISOR_PIN_HASH=$SupervisorPinHash"
    Write-Host "==> Compile-time supervisor PIN hash provisioned via dart-define." -ForegroundColor Cyan
} else {
    Write-Host "==> No supervisor PIN hash provided -> supervisor panel DISABLED in Release build." -ForegroundColor Green
}
if (-not [string]::IsNullOrWhiteSpace($SupervisorPinSalt)) {
    $FlutterBuildArgs += "--dart-define=ARA_SUPERVISOR_PIN_SALT=$SupervisorPinSalt"
}
& fvm @FlutterBuildArgs
if ($LASTEXITCODE -ne 0) {
    Write-Error "Flutter build windows failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

# Security hardening: remove plaintext .env from Release flutter_assets so it is NEVER shipped
$ReleaseEnvPath = "build\windows\x64\runner\Release\data\flutter_assets\.env"
if (Test-Path $ReleaseEnvPath) {
    Remove-Item -Force $ReleaseEnvPath
    Write-Host "==> Removed plaintext .env from Release bundle ($ReleaseEnvPath)" -ForegroundColor Green
}
if (Test-Path $ReleaseEnvPath) {
    Write-Error "Security check failed: $ReleaseEnvPath still exists in Release bundle!"
    exit 1
}

# Clean up Release flutter_windows.dll + flutter_build unpack stamps so a subsequent
# `fvm flutter run -d windows` (Debug mode) unpacks Debug cpp_client_wrapper & DLL cleanly!
Remove-Item -Force "windows\flutter\ephemeral\flutter_windows.dll*" -ErrorAction SilentlyContinue
Remove-Item -Force "build\windows\x64\runner\Debug\flutter_windows.dll" -ErrorAction SilentlyContinue
Remove-Item -Force "build\windows\app.so" -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force ".dart_tool\flutter_build" -ErrorAction SilentlyContinue

Write-Host "==> Detecting Inno Setup Compiler (ISCC)..." -ForegroundColor Yellow
$IsccPath = $null
if (Get-Command "iscc" -ErrorAction SilentlyContinue) {
    $IsccPath = "iscc"
} elseif (Test-Path "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe") {
    $IsccPath = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
} elseif (Test-Path "C:\Program Files (x86)\Inno Setup 6\ISCC.exe") {
    $IsccPath = "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
} elseif (Test-Path "C:\Program Files\Inno Setup 6\ISCC.exe") {
    $IsccPath = "C:\Program Files\Inno Setup 6\ISCC.exe"
}

if (-not $IsccPath) {
    Write-Error "Inno Setup compiler (ISCC.exe) not found. Please install Inno Setup 6 from https://jrsoftware.org/isdl.php"
    exit 1
}

Write-Host "==> Compiling Windows Installer with Inno Setup ($IsccPath)..." -ForegroundColor Yellow
$MaxAttempts = 3
for ($Attempt = 1; $Attempt -le $MaxAttempts; $Attempt++) {
    & $IsccPath "/DMyAppVersion=$Version" "inno_setup.iss"
    if ($LASTEXITCODE -eq 0) {
        break
    }
    if ($Attempt -lt $MaxAttempts) {
        Write-Warning "Inno Setup encountered a temporary file lock (attempt $Attempt/$MaxAttempts). Retrying in 2 seconds..."
        Start-Sleep -Seconds 2
    } else {
        Write-Error "Inno Setup compilation failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
}

$InstallerPath = Join-Path $ProjectRoot "build\windows\ARA_Assessment_Setup.exe"
if (Test-Path $InstallerPath) {
    Unblock-File -Path $InstallerPath -ErrorAction SilentlyContinue
    $ZipPath = Join-Path $ProjectRoot "build\windows\ARA_Assessment_Setup.zip"
    Compress-Archive -Path $InstallerPath -DestinationPath $ZipPath -Force
    Unblock-File -Path $ZipPath -ErrorAction SilentlyContinue

    $SemVer = ($Version -split '\+')[0]
    $VersionedExePath = Join-Path $ProjectRoot "build\windows\ARA_Assessment_Setup_v$SemVer.exe"
    $VersionedZipPath = Join-Path $ProjectRoot "build\windows\ARA_Assessment_Setup_v$SemVer.zip"
    Copy-Item -Path $InstallerPath -Destination $VersionedExePath -Force
    Copy-Item -Path $ZipPath -Destination $VersionedZipPath -Force
    Unblock-File -Path $VersionedExePath -ErrorAction SilentlyContinue
    Unblock-File -Path $VersionedZipPath -ErrorAction SilentlyContinue

    $Item = Get-Item $InstallerPath
    $SizeMB = [math]::Round($Item.Length / 1MB, 2)
    $Hash = (Get-FileHash -Path $InstallerPath -Algorithm SHA256).Hash
    Write-Host "`n==========================================================" -ForegroundColor Green
    Write-Host " [SUCCESS] Windows Installer created successfully!" -ForegroundColor Green
    Write-Host " EXE  : $($Item.FullName)" -ForegroundColor Green
    Write-Host " ZIP  : $ZipPath" -ForegroundColor Green
    Write-Host " Size : $SizeMB MB" -ForegroundColor Green
    Write-Host " SHA256: $Hash" -ForegroundColor Green
    Write-Host "==========================================================" -ForegroundColor Green
} else {
    Write-Warning "Build completed, but $InstallerPath was not found."
}
