<#
.SYNOPSIS
    Fast Headless Flutter Automated E2E + Dual Video Recorder (.mp4 + .webm + PNG checkpoints) for ARA Assessment.
.DESCRIPTION
    Supports two execution modes:
      - visual (default, ~10-20s, zero C++ rebuild, zero window popup):
          Runs headless `fvm flutter test --no-pub --dart-define=E2E_FRAMES_DIR=...` using
          `AraVisualE2eRecorder` (real system fonts, animated pointer dot, step banner,
          RepaintBoundary frames, checkpoint PNGs) and encodes universal H.264 .mp4 + .webm
          via `scripts/testing/flutter_video_recorder.py`.
      - windows-integration (optional real native Windows integration_test recording):
          Runs `fvm flutter test <TestFile> -d windows --no-pub` while recording the live
          visible Windows window (`ARA Assessment`) via `ffmpeg -f gdigrab`.
#>
param(
    [ValidateSet("visual", "windows-integration")]
    [string]$Mode = "visual",
    [string]$TestFile = "test/e2e/ara_ui_parity_visual_e2e_test.dart",
    [string]$ScenarioName = "",
    [string]$WindowTitle = "ARA Assessment",
    [int]$Fps = 15,
    [switch]$NoWebm,
    [switch]$AutoOpenVideo
)

$ErrorActionPreference = "Stop"
$RootDir = (Resolve-Path "$PSScriptRoot\..\..").Path
$RecorderPy = Join-Path $RootDir "scripts\testing\flutter_video_recorder.py"
$VideosRoot = Join-Path $RootDir "e2e_videos"

if ([string]::IsNullOrWhiteSpace($ScenarioName)) {
    $ScenarioName = [System.IO.Path]::GetFileNameWithoutExtension($TestFile)
}

$Timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$RunDir = Join-Path $VideosRoot "${Timestamp}_${ScenarioName}"
New-Item -ItemType Directory -Force -Path $RunDir | Out-Null
$OutputBase = Join-Path $RunDir $ScenarioName

Write-Host "======================================================================" -ForegroundColor Cyan
Write-Host " [ARA Assessment Flutter E2E Video Runner] Mode=$Mode" -ForegroundColor Cyan
Write-Host " TestFile   : $TestFile" -ForegroundColor Cyan
Write-Host " OutputDir  : $RunDir" -ForegroundColor Cyan
Write-Host "======================================================================" -ForegroundColor Cyan

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$testExitCode = 0

if ($Mode -eq "visual") {
    $FramesDir = Join-Path $RunDir "frames"
    New-Item -ItemType Directory -Force -Path $FramesDir | Out-Null

    Push-Location $RootDir
    try {
        $flutterArgs = @(
            "flutter", "test",
            "--no-pub",
            "--reporter", "expanded",
            "--dart-define=E2E_FRAMES_DIR=$FramesDir",
            $TestFile
        )
        & fvm @flutterArgs
        $testExitCode = $LASTEXITCODE
    } finally {
        Pop-Location
    }

    if ($testExitCode -ne 0) {
        Write-Error "Visual E2E test failed with exit code $testExitCode"
        exit $testExitCode
    }

    $pyArgs = @($RecorderPy, "encode-frames", "--frames-dir", $FramesDir, "--output-base", $OutputBase)
    if ($NoWebm) { $pyArgs += "--no-webm" }
    & python @pyArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Error "Video encoding failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
}
elseif ($Mode -eq "windows-integration") {
    $FramesDir = Join-Path $RunDir "frames"
    New-Item -ItemType Directory -Force -Path $FramesDir | Out-Null

    $flutterCmd = @(
        "fvm", "flutter", "test",
        $TestFile,
        "-d", "windows",
        "--no-pub",
        "--reporter", "expanded",
        "--dart-define=E2E_FRAMES_DIR=$FramesDir"
    )

    $pyArgs = @(
        $RecorderPy, "record-window",
        "--output-base", $OutputBase,
        "--window-title", $WindowTitle,
        "--fps", "$Fps",
        "--wait-window-sec", "180",
        "--cwd", $RootDir
    )
    if ($NoWebm) { $pyArgs += "--no-webm" }
    $pyArgs += "--"
    $pyArgs += $flutterCmd

    & python @pyArgs
    $testExitCode = $LASTEXITCODE

    if (Test-Path (Join-Path $FramesDir "manifest.json")) {
        $internalBase = "${OutputBase}_internal"
        $pyEnc = @($RecorderPy, "encode-frames", "--frames-dir", $FramesDir, "--output-base", $internalBase)
        if ($NoWebm) { $pyEnc += "--no-webm" }
        & python @pyEnc
    }

    if ($testExitCode -ne 0) {
        Write-Error "Windows integration E2E failed with exit code $testExitCode"
        exit $testExitCode
    }
}

$sw.Stop()
$Mp4File = "${OutputBase}.mp4"
Write-Host "`n[PASS] ARA Flutter E2E Video completed in $([math]::Round($sw.Elapsed.TotalSeconds, 1))s" -ForegroundColor Green
Write-Host "  MP4 : $Mp4File" -ForegroundColor Green
if (-not $NoWebm) {
    Write-Host "  WebM: ${OutputBase}.webm" -ForegroundColor Green
}
Write-Host "  PNGs: ${OutputBase}_checkpoints" -ForegroundColor Green

if ($AutoOpenVideo -and (Test-Path $Mp4File)) {
    Start-Process $Mp4File
}
