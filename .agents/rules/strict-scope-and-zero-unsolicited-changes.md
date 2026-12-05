---
trigger: always_on
---

# Strict Scope Discipline & Zero Unsolicited Changes ("Jangan Nyenggol Fitur Lain")

Every AI coding agent working on `ara_desktop` MUST strictly honor **minimal surgical scope** and **100% visual UI parity**:

## 1. Hard Prohibitions
- **NEVER change visible UI layout, colors (`#2B2B2B`, `#1E1E1E`, `#00AEF0`, `#00E5FF`), top-bar heights (`30px` desktop / `44px` mobile), button labels (`Utilities`, `Refresh`, `Force Kamera`), or loading/error overlays (`ARA Assessment`)** unless the user explicitly asks for a visual UI change.
- **NEVER opportunistically refactor unrelated modules or native runners** (e.g., do not touch macOS/Android/iOS native kiosk hooks or installer scripts when optimizing a Windows Dart/C++ path unless strictly required).
- **NEVER regress known safety fixes** (Optimus `TextureBridgeFallback`, no `/arch:AVX2`, default WebView2 env, macOS `.normal` window level, `DEV_MODE` watchdog liveness).

## 2. Mandatory Pre-Edit Scope Gate
1. Name the minimal file list strictly required by the task.
2. Audit shared services (`KioskSecurityService`, `AssessmentDetector`, `WebViewScreen`, `packages/flutter_inappwebview_windows`) to guarantee untouched platforms keep 100% identical behavior.
3. Report out-of-scope findings briefly under **`Saran Opsional (Di Luar Scope — Tidak Diubah)`** instead of silently editing them.
