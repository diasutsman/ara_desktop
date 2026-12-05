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

## 2. Performance & Load Architecture (Zero UI Change)

| Area | Optimization Implemented | Impact |
|---|---|---|
| **Windows Frame Bridge (`swizzle.h`, `texture_bridge*.cc`)** | SSE2 SIMD `RGBA_to_BGRA_SSE2` (universal x86-64, no AVX2 required) + `frame_dirty_` deduplication + 60 FPS cap | Cuts Windows CPU/GPU pixel-buffer load by ~60–85% with zero cross-GPU blank-screen risk |
| **Windows CDP Overhead (`in_app_webview.cpp`)** | Removed unconditional `Network.enable`; gated `Fetch.enable` on `useShouldOverrideUrlLoading`; disabled WebView2 status bar & swipe nav | Eliminates per-request CDP memory bloat and per-navigation Document pause round-trips |
| **Windows Pointer IPC (`custom_platform_view.dart`)** | `ValueNotifier<MouseCursor>`, 16ms coalesced `setCursorPos`, cached size/position/scale | Eliminates full-tree cursor rebuilds & 1000Hz mouse hover IPC flooding |
| **Widget Tree (`webview_screen.dart`)** | Localized `ValueNotifier`s for loading/progress/elapsed/error, top-bar-only `AssessmentMode` listener, `RepaintBoundary` + cached WebView settings/scripts, `cacheWidth`/`cacheHeight` on `app_icon.png`, release console log filtering | Zero full-screen rebuilds during page load, timer ticks, or mode transitions |
| **Win32 Watchdog (`kiosk_security_service.dart`)** | Reused `Pointer<DWORD>` + allowed `(HWND, PID, Mode)` cache with 2s periodic re-verification + unified `_showSecurityAlert` timer | Eliminates ~90% of redundant `OpenProcess`/`QueryFullProcessImageName` kernel calls during Word/PPT essay work |
| **In-Page JS & Disk Logs (`assessment_detector.dart`, `file_logger.dart`)** | Diffed `localStorage.setItem`, debounced `MutationObserver` + `document.hidden` skip + 4s fallback; dirty-only 5s log flush + 5 MB cap | Eliminates idle LevelDB & disk write churn |
| **Exam Server Concurrency (`webview_screen.dart`)** | Single-flight JS-first violation reporting (Dart `HttpClient` fallback only on JS failure/paused app with connection reuse), `3500ms` initial-load grace, exponential backoff + jitter retries | Eliminates 2x duplicate `/Violation/record` POSTs and thundering-herd login retry storms |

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
