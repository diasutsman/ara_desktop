# Repository Scope & Architecture Context (`ara_desktop`)

## Language
- **ARA Assessment Wrapper (`ara_desktop`)** — Cross-platform Flutter (3.47.5 / Dart 3.13.4 via FVM) kiosk browser wrapping `https://ara-assessment.com/assess` across Windows, macOS, Android, and iOS with WebRTC camera/mic auto-grant, Office utilities (`WINWORD.EXE`, `EXCEL.EXE`, `POWERPNT.EXE`), and proctoring violation tracking inside ONE standalone installer (`v1.0.9+10`).
- **Vendored Windows WebView2 Fork (`packages/flutter_inappwebview_windows`)** — Local path-overridden fork of `flutter_inappwebview_windows` running in **Direct Native Child HWND mode (`FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON`)** with ZERO D3D11/DXGI/CPU pixel copies (smooth on Optimus, VMs/WARP, RDP, and live webcam previews), gated `WebResourceRequested`/CDP, native `ExecuteScript`, strict HTTPS+scheme allowlist, COM lockdown, C++ console filtering, and full 19-token cleanup.
- **Release Security Hardening** — Zero `.env` asset bundled in Release; `EnvConfig` & `KioskSecurityService` reject all dev/bypass/local mutators in `kReleaseMode`; Supervisor panel disabled unless provisioned with compile-time PBKDF2-HMAC-SHA256 `--dart-define=ARA_SUPERVISOR_PIN_HASH` (strictly `Ctrl+Shift+Alt+F12`, zero dev/unlock buttons); `main.cpp` pins DLL search order, enforces single-instance mutex, strips env vars, and scrubs HKCU WebView2 overrides; `kiosk_security_service.dart` anchors all `_essayWhitelist` executables to drive-root paths and handles UIPI-elevated windows without flickering.
- **Visual Parity Invariant** — Performance and security improvements MUST keep the exact visual layout (`30px` desktop bar / `44px` mobile bar, `#2B2B2B` dark chrome, `Utilities` + `Refresh` + `Force Kamera` + `MODE UJIAN AKTIF` badge, `ARA Assessment` branded loading overlay) 100% identical unless UI changes are explicitly requested.
  _Avoid_: "re-enabling `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` or `/arch:AVX2`", "bundling `.env` in Release or opening Supervisor Panel on double-click / `Ctrl+F12`", "calling synchronous `ShellExecuteExW(SEE_MASK_NOASYNC)` on the Win32 UI thread", "enabling `Network.enable` or unconditional `AddWebResourceRequestedFilter(L\"*\")`", "wrapping `InAppWebView` inside a top-level `setState`/`ValueListenableBuilder`".

## Relationships
- `lib/main.dart` installs `FileLogger`, sets SSL `HttpOverrides`, initializes `EnvConfig`, shows the desktop window (`window_manager`), warms up `WebViewEnvironmentService` (default env backed by `WEBVIEW2_USER_DATA_FOLDER` set in `windows/runner/main.cpp`), and initializes `KioskSecurityService`.
- `lib/ui/webview_screen.dart` hosts `InAppWebView` inside a `RepaintBoundary` with cached settings/scripts, localized `ValueNotifier` overlays, top-bar-scoped `AssessmentMode` listener, `Force Kamera` diagnostics, and `AssessmentDetector` JS bridge callbacks.
- `lib/services/kiosk_security_service.dart` enforces unified exam lockdown (Win32 200ms cached-HWND watchdog + `ara_desktop/kiosk_hook`, macOS `NSWorkspace`/`NSApplication.PresentationOptions`, Android/iOS `immersiveSticky` + `FLAG_SECURE` + `ara_desktop/mobile_kiosk`).

---

# Performance & Load Resilience Context

## Language
- **Client-Side Load Pipeline** — The combination of Windows D3D11→CPU pixel-buffer capture (`TextureBridgeFallback` + `RGBA_to_BGRA_SSE2` + `frame_dirty_` + 60 FPS cap), `CustomPlatformView` cursor/hover IPC coalescing, localized `ValueNotifier` widget updates, cached-HWND watchdog checks, diffed JS `localStorage` writes, and dirty-only `FileLogger` flushing.
- **Server-Side Load Protection** — Preventing exam-start retry storms and duplicate violation POSTs via: (1) JS-bridge-first single-flight violation reporting (`shouldSendDirectViolationFallback`) with pooled `HttpClient`; (2) exponential backoff + randomized jitter (`WebViewScreen.computeAutoRetryDelay`) on transient navigation errors; and (3) `3500ms` Windows missing-`onLoadStart` grace window.
  _Avoid_: "firing both JS `fetch` and Dart `HttpClient` unconditionally on every violation", "fixed 800ms auto-retry without jitter", "calling `localStorage.setItem` unconditionally inside a 2s `setInterval`", "calling `setState` on `onProgressChanged` or 1s loading ticks".

---

# Safe Exam Browser (SEB) Interoperability Context

## Language
- **Official SEB Ecosystem Reality** — Safe Exam Browser (ETH Zurich) publishes **NO official Flutter package on `pub.dev`** and **NO official Android app**; official SEB runs as standalone native apps on Windows (`seb-win`), macOS (`seb-mac`), and iOS/iPadOS (`seb-ios`).
- **SEB Config File (`ARA_Assessment.seb`)** — Official XML plist config in the repo root targeting `https://ara-assessment.com/assess` with Word & PowerPoint whitelisted on Windows (`os=1`) and macOS (`os=0`) and camera/microphone enabled.
- **Single Standalone `.exe` Only (Zero External SEB Required)** — Participants install ONLY our ONE installer (`ARA_Assessment_Setup.exe`), with all kiosk lockdown, Word/PowerPoint switching, camera proctoring, and WebView2 optimizations built natively inside `ara_desktop` (no separate Safe Exam Browser download needed).
  _Avoid_: "blocking `seb://`/`sebs://` as unknown external schemes", "claiming an unofficial third-party pub.dev wrapper is an official SEB SDK", "spoofing SEB cryptographic Browser Exam Key / Config Key".

---

# Automated 3-Layer Verification & Visual E2E Context

## Language
- **3-Layer Verification Gate (`scripts/testing/run_all_tests.ps1`)** — Single PowerShell entrypoint executing `fvm flutter analyze` -> Layer 1 Unit tests -> Layer 2 Integration tests -> Layer 3 Headless Visual Flutter E2E (`test/e2e/*_visual_e2e_test.dart`) encoding H.264 `.mp4` + `.webm` + crisp real-font PNG checkpoints (`e2e_videos/`).
- **Real-Font Visual E2E Recorder (`test/helpers/ara_visual_e2e_recorder.dart`)** — Loads system/Flutter TTF/OTF fonts via `dart:ui.loadFontFromList` so `RepaintBoundary` frames render human-readable typography (zero `Ahem` square boxes) silently without popping up focus-stealing OS windows.
  _Avoid_: "claiming UI parity without inspecting captured PNG checkpoints via `read_file`", "running visible foreground desktop tests that hijack developer focus during routine verification".
