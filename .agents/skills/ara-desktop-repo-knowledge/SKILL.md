---
name: ara-desktop-repo-knowledge
description: Core repository onboarding knowledge, multi-platform architecture, kiosk invariants, release history, and chronological bugfix ledger for ARA Assessment (ara_desktop).
---

# ARA Assessment (`ara_desktop`) — Repository Knowledge

Use this skill when onboarding, debugging, optimizing, or releasing `ara_desktop` across Windows, macOS, Android, and iOS.

---

## 1. Product Purpose & Runtime Architecture

- **Product**: `ARA Assessment` (`ara_desktop`), a locked-down cross-platform exam browser wrapping `https://ara-assessment.com/assess` with multi-platform kiosk proctoring, authorized Office document switching (Microsoft Word / PowerPoint), camera/mic diagnostics (`Force Kamera`), and Safe Exam Browser (`seb://`/`sebs://`/`.seb`) interoperability.
- **Stack**: Flutter `3.47.5` / Dart `3.13.4` via FVM (`.fvmrc`), `flutter_inappwebview` + vendored Windows fork (`packages/flutter_inappwebview_windows`), Win32 FFI (`win32`, `ffi`), `window_manager`, `permission_handler`, `url_launcher`.

### Directory Map
- `lib/main.dart`: App entry, `FileLogger.install()`, Windows single-instance / desktop window setup, `EnvConfig.initialize()`.
- `lib/ui/webview_screen.dart`: Main screen chrome (`30px` desktop bar, `44px` mobile bar), localized `ValueNotifier` overlays (loading, error, violation alert), `InAppWebView` inside `RepaintBoundary`, `Force Kamera` dialog, Supervisor Dialog (`Ctrl+Shift+F12`), violation reporting, and SEB handoff.
- `lib/services/kiosk_security_service.dart`: Mode state machine (`normal`, `exam`, `strictExam`, `essayExam`), Win32 foreground watchdog (cached allowed-HWND fast path + 10-tick re-verify), Win32/macOS/Android/iOS lockdown bridges, Office session allowance, and proctoring violation emission.
- `lib/services/assessment_detector.dart`: Injected JS bridge (`AT_DOCUMENT_START`) with diffed `localStorage`, debounced `MutationObserver`, `document.hidden` skip, URL/DOM exam detection, and Office click interception.
- `lib/services/webview_environment_service.dart`: Default Windows WebView2 environment creation (`%LOCALAPPDATA%\ARA Assessment\WebView2Data`).
- `lib/services/office_launcher_service.dart` & `office_document_service.dart`: Windows `shellOpen` / macOS / mobile Office app & document launching.
- `lib/services/file_logger.dart`: Daily desktop file logger (`%LOCALAPPDATA%\ARA Assessment\logs\ara_YYYY-MM-DD.log`, 7-day retention, dirty-only 5s flush, 5 MB daily cap).
- `packages/flutter_inappwebview_windows/`: Vendored Windows WebView2 plugin (SSE2 RGBA->BGRA swizzle, `frame_dirty_` check, 60 FPS cap, CDP `Fetch`/`Network` gating, localized cursor `ValueNotifier`, 16ms hover coalescing).
- `windows/runner/`: Native C++ runner (`flutter_window.cpp` hosts `ara_desktop/kiosk_hook` MethodChannel, keyboard hook, camera registry helper, `shellOpen`, WDA_EXCLUDEFROMCAPTURE).
- `macos/Runner/MainFlutterWindow.swift`: macOS kiosk MethodChannel, screen capture protection, Office switching.
- `ARA_Assessment.seb`: Official Safe Exam Browser XML plist profile synced with `https://ara-assessment.com/assess` + Word/PowerPoint allowlist (Windows & macOS).

---

## 2. Critical Historical Invariants (Never Break)

1. **Windows WebView2 Compatibility (`v1.0.5`–`v1.0.7`)**:
   - Keep `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` and NO `/arch:AVX2` flag in `packages/flutter_inappwebview_windows/windows/CMakeLists.txt` (prevents hybrid Intel+NVIDIA Optimus blank screens and non-AVX2 Celeron crashes).
   - Keep `useShouldOverrideUrlLoading: false` on Windows (`!_isWindows`) so CDP `Fetch.requestPaused` never deadlocks initial navigation.
   - Use `WebViewEnvironment.create(settings: WebViewEnvironmentSettings(userDataFolder: ...))` without slow extra Chromium flags that stall initialization.
2. **Visual UI Parity**:
   - Never alter visible chrome colors (`#2B2B2B`, `#1E1E2E`, `#00AEF0`, `#00E5FF`), top-bar heights (`30px` desktop, `44px` mobile), labels (`Utilities`, `Refresh`, `Force Kamera`, `MODE UJIAN AKTIF`), or dialog structures without explicit user approval.
3. **Chronological Ledger**:
   - Read [chronological-bugfix-and-commit-ledger.md](references/chronological-bugfix-and-commit-ledger.md) before modifying sensitive native or WebView subsystems.
