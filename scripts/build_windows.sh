#!/bin/bash
set -e

# Disable MSYS/Git Bash automatic POSIX-to-Windows path conversion for CLI switches (e.g. /DMyAppVersion)
export MSYS_NO_PATHCONV=1

# Get the absolute path to the directory containing this script
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

cd "$PROJECT_ROOT"

# Extract version from pubspec.yaml
VERSION=$(grep '^version:' "$PROJECT_ROOT/pubspec.yaml" | head -n 1 | awk '{print $2}' | tr -d '\r')
if [ -z "$VERSION" ]; then
  VERSION="1.0.0+1"
fi

echo "=========================================================="
echo " Building ARA Assessment Windows Release & Installer"
echo " Version: $VERSION"
echo "=========================================================="

echo "==> Running Flutter build windows (release)..."
rm -f "$PROJECT_ROOT/windows/flutter/ephemeral/flutter_windows.dll"* "$PROJECT_ROOT/build/windows/x64/runner/Debug/flutter_windows.dll"
BUILD_DEFINES=()
if [ -n "${ARA_SUPERVISOR_PIN_HASH:-}" ]; then
  BUILD_DEFINES+=("--dart-define=ARA_SUPERVISOR_PIN_HASH=${ARA_SUPERVISOR_PIN_HASH}")
  echo "==> Compile-time supervisor PIN hash provisioned via dart-define."
else
  echo "==> No supervisor PIN hash provided -> supervisor panel DISABLED in Release build."
fi
if [ -n "${ARA_SUPERVISOR_PIN_SALT:-}" ]; then
  BUILD_DEFINES+=("--dart-define=ARA_SUPERVISOR_PIN_SALT=${ARA_SUPERVISOR_PIN_SALT}")
fi
fvm flutter build windows --release "${BUILD_DEFINES[@]}"

# Security hardening: never ship plaintext .env inside Release flutter_assets
rm -f "$PROJECT_ROOT/build/windows/x64/runner/Release/data/flutter_assets/.env"
if [ -f "$PROJECT_ROOT/build/windows/x64/runner/Release/data/flutter_assets/.env" ]; then
  echo "ERROR: Security check failed — .env still exists in Release bundle!"
  exit 1
fi

# Clean up Release flutter_windows.dll from windows/flutter/ephemeral so a subsequent
# `fvm flutter run -d windows` (Debug mode) regenerates the Debug JIT engine DLL cleanly!
rm -f "$PROJECT_ROOT/windows/flutter/ephemeral/flutter_windows.dll"* "$PROJECT_ROOT/build/windows/x64/runner/Debug/flutter_windows.dll" "$PROJECT_ROOT/build/windows/app.so"

echo "==> Detecting Inno Setup Compiler (ISCC)..."
ISCC_CMD=""
if command -v iscc >/dev/null 2>&1; then
  ISCC_CMD="iscc"
elif [ -f "$HOME/AppData/Local/Programs/Inno Setup 6/ISCC.exe" ]; then
  ISCC_CMD="$HOME/AppData/Local/Programs/Inno Setup 6/ISCC.exe"
elif [ -f "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" ]; then
  ISCC_CMD="/c/Program Files (x86)/Inno Setup 6/ISCC.exe"
elif [ -f "/c/Program Files/Inno Setup 6/ISCC.exe" ]; then
  ISCC_CMD="/c/Program Files/Inno Setup 6/ISCC.exe"
else
  echo "ERROR: Inno Setup compiler (ISCC.exe) not found."
  echo "Please install Inno Setup 6 from https://jrsoftware.org/isdl.php"
  exit 1
fi

echo "==> Compiling Windows Installer with Inno Setup..."
"$ISCC_CMD" "/DMyAppVersion=$VERSION" inno_setup.iss

SETUP_FILE="$PROJECT_ROOT/build/windows/ARA_Assessment_Setup.exe"
if [ -f "$SETUP_FILE" ]; then
  echo ""
  echo "=========================================================="
  echo " [SUCCESS] Windows Installer created successfully!"
  echo " Output: $SETUP_FILE"
  echo "=========================================================="
else
  echo "Warning: Build completed, but $SETUP_FILE was not found."
fi
