# ARA Assessment (`ara_desktop`) — Developer Knowledge & Cheatsheet

Architecture atlas, performance invariants, SEB integration reference, and build/test commands for `ara_desktop`.

> **Self-Improving Knowledge Rule**: After every feature, bugfix, or performance change, execute `.agents/skills/self-improving-skill-loop/SKILL.md` (`OBSERVE -> INSPECT -> AMEND -> EVALUATE`) and append a `BEFORE` vs `AFTER` entry to `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`.

---

## 1. Tech Stack & Project Structure

- **Flutter / Dart**: Flutter `3.47.5` (stable), Dart `3.13.4` managed via FVM (`.fvmrc`).
- **Primary Platforms**: Windows 10/11 (WebView2 + Win32 Runner), macOS 10.11+ (WKWebView + Swift Runner), Android (Android WebView + Kotlin), iOS (WKWebView + SwiftPM).
- **Portal Target**: `https://ara-assessment.com/assess` (production default in `kReleaseMode`).

```text
ara_desktop/
├── AGENTS.md / CLAUDE.md / GEMINI.md / CONTEXT.md / KNOWLEDGE.md
├── ARA_Assessment.seb                      # Official Safe Exam Browser XML plist config (Win + macOS)
├── lib/
│   ├── main.dart                           # FileLogger, SSL HttpOverrides, EnvConfig, WindowManager, KioskService
│   ├── config/env_config.dart              # .env loader & release-safe production URL guard
│   ├── services/
│   │   ├── assessment_detector.dart        # Route/DOM detector, diffed localStorage, Office click bridge
│   │   ├── file_logger.dart                # Dirty-only 5s flush, 5MB daily cap, 7-day rotation
│   │   ├── kiosk_security_service.dart     # Win32 cached-HWND watchdog, macOS/mobile kiosk & Office session
│   │   ├── office_document_service.dart    # Cookie-aware doc download & native Office launcher
│   │   ├── office_launcher_service.dart    # Cross-platform Word/Excel/PowerPoint launcher
│   │   └── webview_environment_service.dart# Fast WebView2 runtime check + silent bootstrapper fallback
│   └── ui/webview_screen.dart              # Full-bleed WebView, localized ValueNotifiers, Force Kamera, Supervisor dialog
├── packages/flutter_inappwebview_windows/  # Patched Windows WebView2 fork (SSE2 swizzle, frame_dirty_, CDP gating)
├── windows/runner/                         # Win32 main.cpp (WEBVIEW2_USER_DATA_FOLDER), kiosk_hook.cpp, flutter_window.cpp
├── macos/Runner/MainFlutterWindow.swift    # macOS 10.11+ SSL auto-trust, Spaces lockdown, normal startup mode
├── android/app/src/main/kotlin/.../        # MainActivity.kt (FLAG_SECURE, openDocument), AraDocumentFileProvider.kt
├── ios/Runner/AppDelegate.swift            # AraMobileKioskPlugin (UIDocumentInteractionController)
├── scripts/
│   ├── build_windows.ps1 / build_macos.sh  # Release packaging & Inno Setup / universal macOS .pkg/.dmg
│   └── testing/                            # run_all_tests.ps1, run_flutter_e2e_video.ps1, flutter_video_recorder.py
└── test/                                   # Layer 1 Unit, Layer 2 Integration, Layer 3 Visual E2E (test/e2e/)
```

---

## 2. Performance, Security & Load Architecture (Zero UI Change)

| Area | Optimization / Hardening Implemented | Impact |
|---|---|---|
| **Windows WebView2 Pipeline (`CMakeLists.txt`, `custom_platform_view.*`)** | **Direct Native Child HWND (`FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON`)** with ZERO D3D11/DXGI/DirectComposition/CPU pixel copies + native dark Win32 `TrackPopupMenuEx` for `Utilities` | Eliminates CPU/WARP/RDP/webcam rendering bottlenecks completely (`<0.04%` idle CPU, `106 MB` RAM) |
| **Windows WebView2 C++ IPC & Lockdown (`in_app_webview.cpp`)** | Gated `AddWebResourceRequestedFilter` on `useShouldInterceptRequest`; native `ICoreWebView2::ExecuteScript` for page-world JS; dropped `log`/`debug`/`info` in C++ in Release; strict HTTPS+scheme allowlist; full 19-token cleanup | Cold launch -> DOM ready **1.76s**; zero per-resource COM deferral storms; zero OS URI protocol escapes |
| **Native Win32 Runner (`main.cpp`, `kiosk_hook.cpp`)** | Offloaded `shellOpen` (`WM_APP_SHELL_OPEN_RESULT`) & camera settings to background `std::thread`s; UIPI token elevation check + async `ShowWindowAsync`/`SendMessageTimeoutW`; DLL search hardening; single-instance mutex; HKCU & env WebView2 scrubbing | Zero `WH_KEYBOARD_LL` 300ms unhook risk; zero elevated-window flicker/hangs; zero `--remote-debugging-port` or DLL sideloading |
| **Release Security & Supervisor Auth (`env_config.dart`, `supervisor_auth_service.dart`)** | Removed `.env` from Release assets; compile-time PBKDF2-HMAC-SHA256 PIN (`Isolate.run` + monotonic lockout, strictly `Ctrl+Shift+Alt+F12`, fail-closed disabled when unprovisioned); drive-root anchored `_essayWhitelist` paths | Eliminates `.env` tampering, unauthenticated panel bypass, spoofed helper exes, and UI stalls during PIN verification |
| **Widget Tree (`webview_screen.dart`)** | Frame-1 WebView mount; localized `ValueNotifier`s (`_topProgressListenable`, overlays), top-bar-only `AssessmentMode` listener, `RepaintBoundary`, `cacheWidth`/`cacheHeight`, non-blocking `Force Kamera` without UAC freeze | Zero full-screen rebuilds; zero 15s Group Policy camera freeze; 100% visual UI parity |
| **In-Page JS & Disk Logs (`assessment_detector.dart`, `file_logger.dart`)** | Deduplicated `evaluateUrl`, `__araGuard` history hook, diffed `localStorage`, 12s fallback poll, one-shot `notifyDomReady()`; Release skips `debugPrintThrottled` + on-demand one-shot log flush Timer | Zero idle periodic wakeups; 8 total log lines on cold launch |
| **Exam Server Concurrency (`webview_screen.dart`)** | Single-flight JS-first violation reporting (pooled `HttpClient` fallback only on JS failure/paused app), `3500ms` initial-load grace, cancellable jittered exponential backoff | Eliminates 2x duplicate `/Violation/record` POSTs and thundering-herd login retry storms |

---

## 3. Essential Commands

```powershell
# 1. Full 3-Layer Automated Verification Gate (Analyze + Unit + Integration + Visual E2E .mp4/.webm + PNGs)
powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1

# 2. Fast Static Analysis + Unit/Integration Tests Only (Headless)
fvm flutter analyze
fvm flutter test --no-pub

# 3. Run Single Visual E2E Video Suite (Headless, ~10-20s)
powershell -ExecutionPolicy Bypass -File scripts/testing/run_flutter_e2e_video.ps1 `
  -Mode visual `
  -TestFile test/e2e/ara_ui_parity_visual_e2e_test.dart

# 4. Build Windows Release Binary & Inno Setup Installer
fvm flutter build windows --release
powershell -ExecutionPolicy Bypass -File scripts/build_windows.ps1

# 5. Android Build on Multi-Partition Windows Workstation (Keep C: Clean!)
$env:JAVA_HOME='C:\Users\Dias\.jdks\temurin-17'; $env:GRADLE_USER_HOME='D:\Gradle'; $env:TEMP='E:\Temp'; $env:TMP='E:\Temp'
fvm flutter build apk --release
```
