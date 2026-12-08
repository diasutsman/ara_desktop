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
- `lib/services/supervisor_auth_service.dart`: Release-hardened supervisor PIN gate (compile-time PBKDF2-HMAC-SHA256 via `--dart-define=ARA_SUPERVISOR_PIN_HASH`, `Isolate.run` offload, monotonic exponential lockout, fail-closed disabled panel when unprovisioned).
- `lib/services/file_logger.dart`: Daily desktop file logger (`%LOCALAPPDATA%\ARA Assessment\logs\ara_YYYY-MM-DD.log`, 7-day retention, on-demand one-shot flush, 5 MB daily cap, skips `debugPrintThrottled` in Release).
- `packages/flutter_inappwebview_windows/`: Vendored Windows WebView2 plugin (Direct Native Child HWND `FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON`, gated `WebResourceRequested`/CDP, native `ExecuteScript`, strict HTTPS/scheme allowlist, COM lockdown, C++ console filtering, full 19-token cleanup).
- `windows/runner/`: Native C++ runner (`main.cpp` DLL search hardening, single-instance mutex, env/HKCU WebView2 scrubbing, `SHGetKnownFolderPath` data pinning; `kiosk_hook.cpp` keyboard hook, async UIPI takeover, off-UI-thread `shellOpen`/camera threads, native dark `TrackPopupMenuEx`, WDA_EXCLUDEFROMCAPTURE).
- `macos/Runner/MainFlutterWindow.swift`: macOS kiosk MethodChannel, screen capture protection, Office switching.
- `ARA_Assessment.seb`: Official Safe Exam Browser XML plist profile synced with `https://ara-assessment.com/assess` + Word/PowerPoint allowlist (Windows & macOS).

---

## 2. Critical Historical Invariants (Never Break)

1. **Windows WebView2 Direct Native Child HWND & Performance (`v1.0.8+`)**:
   - Keep `FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON` (and `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK OFF`) in `packages/flutter_inappwebview_windows/windows/CMakeLists.txt` — eliminates CPU pixel copy across Optimus laptops, VMs (WARP), RDP, and live webcam previews.
   - Keep `useShouldOverrideUrlLoading: false` and `useShouldInterceptRequest: false` on Windows so WebView2 never stalls on CDP `Fetch.requestPaused` or per-resource `WebResourceRequested` deferrals.
   - Keep default WebView2 environment pinned in `windows/runner/main.cpp` via `SHGetKnownFolderPath` (`WEBVIEW2_USER_DATA_FOLDER`); mount `InAppWebView` on Frame 1.
2. **Release Security Hardening (NON-NEGOTIABLE)**:
   - NEVER re-add `.env` to `pubspec.yaml` assets or read `.env` / enable dev/bypass/local mutators in `kReleaseMode`.
   - Supervisor panel in Release MUST stay strictly gated behind `Ctrl+Shift+Alt+F12` + compile-time PBKDF2-HMAC-SHA256 PIN (disabled when unprovisioned; zero dev/bypass/normal-unlock buttons; never open on double-click or `Ctrl+F12`/`Alt+F12`).
   - Keep strict HTTPS-only `ara-assessment.com` allowlist, strict TLS validation (`CANCEL` untrusted certs in Release), drive-root anchored `isTrustedWhitelistedExecutablePath()` across all `_essayWhitelist` binaries, and HKCU/env WebView2 override scrubbing in `main.cpp`.
3. **Visual UI Parity**:
   - Never alter visible chrome colors (`#2B2B2B`, `#1E1E2E`, `#00AEF0`, `#00E5FF`), top-bar heights (`30px` desktop, `44px` mobile), labels (`Utilities`, `Refresh`, `Force Kamera`, `MODE UJIAN AKTIF`), or dialog structures without explicit user approval.
4. **Chronological Ledger**:
   - Read [chronological-bugfix-and-commit-ledger.md](references/chronological-bugfix-and-commit-ledger.md) before modifying sensitive native or WebView subsystems.
