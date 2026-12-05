<#
.SYNOPSIS
    Unified 3-Layer Automated Verification Gate for ARA Assessment (`ara_desktop`).
.DESCRIPTION
    Executes in order (strictly headless / zero desktop focus stealing):
      1. Static Analysis: `fvm flutter analyze lib test` (0 issues required)
      2. Layer 1 & 2 (Unit + Integration): `fvm flutter test --no-pub`
      3. Layer 3 (Headless Visual E2E + Dual Video .mp4/.webm + PNG Checkpoints):
         `scripts/testing/run_flutter_e2e_video.ps1 -Mode visual`
#>
param(
    [string]$E2eTestFile = "test/e2e/ara_ui_parity_visual_e2e_test.dart",
    [switch]$SkipAnalyze,
    [switch]$SkipVideo
)

$ErrorActionPreference = "Stop"
$RootDir = (Resolve-Path "$PSScriptRoot\..\..").Path
$E2eRunner = Join-Path $PSScriptRoot "run_flutter_e2e_video.ps1"

Write-Host "======================================================================" -ForegroundColor Cyan
Write-Host " [ARA Assessment] Unified 3-Layer Automated Test Gate" -ForegroundColor Cyan
Write-Host " RootDir : $RootDir" -ForegroundColor Cyan
Write-Host "======================================================================" -ForegroundColor Cyan

$totalSw = [System.Diagnostics.Stopwatch]::StartNew()

Push-Location $RootDir
try {
    if (-not $SkipAnalyze) {
        Write-Host "`n[STEP 1/3] Static Analysis (fvm flutter analyze lib test)..." -ForegroundColor Yellow
        & fvm flutter analyze lib test
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Static analysis failed with exit code $LASTEXITCODE"
            exit $LASTEXITCODE
        }
        Write-Host "[OK] Static Analysis passed with 0 issues." -ForegroundColor Green
    }

    Write-Host "`n[STEP 2/3] Layer 1 & 2: Unit & Widget/Integration Tests..." -ForegroundColor Yellow
    & fvm flutter test --no-pub --reporter expanded
    if ($LASTEXITCODE -ne 0) {
        Write-Error "Unit/Integration tests failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
    Write-Host "[OK] All Unit & Integration tests passed." -ForegroundColor Green

    if (-not $SkipVideo) {
        Write-Host "`n[STEP 3/3] Layer 3: Headless Visual E2E + H.264 MP4 & WebM Video..." -ForegroundColor Yellow
        & powershell -ExecutionPolicy Bypass -File $E2eRunner -Mode visual -TestFile $E2eTestFile
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Visual E2E Video gate failed with exit code $LASTEXITCODE"
            exit $LASTEXITCODE
        }
    }
} finally {
    Pop-Location
}

$totalSw.Stop()
Write-Host "`n======================================================================" -ForegroundColor Green
Write-Host " [ALL 3 LAYERS PASSED] Completed in $([math]::Round($totalSw.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
Write-Host " Next: Inspect checkpoint PNGs via Vision QA before final sign-off." -ForegroundColor Green
Write-Host "======================================================================" -ForegroundColor Green
