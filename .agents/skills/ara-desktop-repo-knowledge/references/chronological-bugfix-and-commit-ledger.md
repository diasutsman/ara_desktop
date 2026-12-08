# Chronological Bugfix & Commit Ledger (`ara_desktop`)

Structured history of major architectural fixes, optimizations, and invariants in `ara_desktop`. Always append a new entry when completing meaningful engineering work.

---

## 2026-12-08 — Client QA Release Security Hardening, Direct Native Child HWND WebView2 Pipeline, Async Watchdog/Camera & Pentest/Perf Sign-Off
- **Branch**: `fix/qa-security-webview2-watchdog-camera` (based on `160d9c7`)
- **BEFORE**:
  1. **Unauthenticated Supervisor Panel**: Opened via `Ctrl+F12`, `Alt+F12`, logo double-click, or `MODE UJIAN AKTIF` double-click (tooltip advertised double-click) with zero PIN gate, exposing `Kunci: Normal`, `Development Mode`, `Bypass Lockdown`, `Mode Local`, and `Exit` in Release builds.
  2. **Plaintext `.env` Lockdown Bypass**: `pubspec.yaml` bundled `.env` into user-writable `%LOCALAPPDATA%\Programs\ARA Assessment\data\flutter_assets\.env` and `EnvConfig` read `DEV_MODE`/`DEV_BYPASS_LOCKDOWN` in Release.
  3. **Forced CPU Pixel-Copy WebView2**: `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` copied every frame from D3D11 to CPU, swizzled pixels, and re-uploaded to Flutter up to 60x/s (severe lag/blank loading on VMs/WARP, RDP, and live webcam previews). Additionally, `AddWebResourceRequestedFilter(L"*", ALL)` deferred every subresource, `Runtime.consoleAPICalled` forwarded all JS `console.log` over IPC, and `evaluateJavascript` routed through CDP `Runtime.evaluate`.
  4. **UIPI Elevated-Window Fight & Hang Risk**: 200ms watchdog fought admin/UIPI windows (e.g., Windows Server `ServerManager.exe`) via `PostMessage` + synchronous `ShowWindow` + `AttachThreadInput`, causing endless flicker, 10s violation spam, and hang risk on frozen windows; `shellOpen` ran synchronously with `SEE_MASK_NOASYNC` on the Win32 UI thread (risking 300ms `WH_KEYBOARD_LL` unhook).
  5. **15s `Force Kamera` UI Freeze**: Pressing `Force Kamera` on Group Policy–blocked machines triggered a synchronous 15s UAC/registry freeze on the UI thread and exposed `ms-settings:privacy-webcam` during active exams.
- **Root Cause**: Release builds trusted mutable runtime assets/env/HKCU overrides and lacked compile-time PBKDF2 PIN auth; WebView2 used indirect software texture capture + unconditional `WebResourceRequested`/CDP bridges; Win32 watchdog and ShellExecute lacked UIPI token-integrity checks and off-UI-thread execution.
- **AFTER**:
  - **Direct Native Child HWND WebView2 (`FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON`)**: Eliminated D3D11/DXGI/DirectComposition/GraphicsCapture/CPU pixel-copy entirely (ZERO `d3d11.dll`/`dxgi.dll`/`dcomp.dll` imports in `flutter_inappwebview_windows_plugin.dll`), hosting WebView2 natively inside `CustomPlatformView` with native Win32 dark `TrackPopupMenuEx` for `Utilities` and automatic native HWND hiding when Flutter overlays/dialogs appear.
  - **Deep C++ & Dart Performance Wins**: Gated `AddWebResourceRequestedFilter` on `useShouldInterceptRequest`; switched default-world `evaluateJavascript` to native `ICoreWebView2::ExecuteScript`; dropped JS `log`/`debug`/`info` in C++ before Flutter IPC in Release; mounted Windows `InAppWebView` on Frame 1; offloaded `shellOpen` (via `WM_APP_SHELL_OPEN_RESULT`) & camera settings to background `std::thread`s; offloaded 100k-iteration PBKDF2 PIN verification to `Isolate.run` with preallocated `_sha256Fixed96`; deduplicated `evaluateUrl` & `WM_WINDOWPOSCHANGED`; switched `FileLogger` to on-demand one-shot `Timer` and skipped `debugPrintThrottled` in Release; stripped ~180 lines of dead UAH code and cached `uxtheme.dll` procs.
  - **Release Security Hardening (30/30 Pentest Findings Verified Fixed)**:
    - Created `lib/services/supervisor_auth_service.dart` (compile-time PBKDF2-HMAC-SHA256 verifier via `--dart-define=ARA_SUPERVISOR_PIN_HASH`, monotonic stopwatch exponential lockout 60s/120s/300s, fail-closed disabled panel when unprovisioned, strictly `Ctrl+Shift+Alt+F12` only, zero dev/bypass/unlock actions in Release).
    - Removed `.env` from `pubspec.yaml` assets + `build_windows.ps1` strips Release `.env`; `EnvConfig` & `KioskSecurityService` ignore `.env` and block all dev/bypass/local mutations in `kReleaseMode`.
    - `windows/runner/main.cpp` pins DLL search order (`SetDllDirectoryW(L"")` + `SetDefaultDllDirectories`, zero static `dwmapi`/`uxtheme` imports), enforces single-instance mutex (`FindWindowW` with `L"ARA Assessment"`), strips `WEBVIEW2_*`/`HTTP_PROXY`/`FLUTTER_ENGINE_SWITCHES`, normalizes `LOCALAPPDATA` via `SHGetKnownFolderPath`, and scrubs HKCU WebView2 overrides (including `ChannelSearchKind` and renamed exe basename via `GetModuleFileNameW`).
    - Enforced strict HTTPS-only `ara-assessment.com` allowlist + strict scheme allowlist (`isAllowedMainFrameUrl`/`isAllowedSubframeUrl`), `MIXED_CONTENT_NEVER_ALLOW`, strict TLS verification (`CANCEL` untrusted certs in Release), `AreDevToolsEnabled=FALSE`, `AreBrowserAcceleratorKeysEnabled=FALSE`, `AreDefaultContextMenusEnabled=FALSE`, `IsBuiltInErrorPageEnabled=FALSE`, `HiddenPdfToolbarItems` bitmask, fail-closed `_launchOfficeScheme()` & `OfficeDocumentService` redirect checks, and drive-root anchored `isTrustedWhitelistedExecutablePath()` across all `_essayWhitelist` binaries.
    - Upgraded Win32 watchdog with `OpenProcessToken` + `TokenElevation`/`TokenIntegrityLevel` UIPI detection, async `ShowWindowAsync`/`SendMessageTimeoutW`, bounded 1.5s retry cooldown for non-elevated windows, immediate latch + 30s violation heartbeat + privacy curtain (`Sesi Ujian Dijeda Sementara`) for UIPI-elevated windows, and non-blocking `Force Kamera` diagnostics without UAC freeze or Windows Settings escape during exams.
    - Enabled optional enterprise admin install via `PrivilegesRequiredOverridesAllowed=dialog commandline` + `DefaultDirName={autopf}\ARA Assessment` in `inno_setup.iss` while keeping default zero-admin standalone `ARA_Assessment_Setup.exe`.
- **Verification**:
  - 3-Layer Automated Gate (`scripts/testing/run_all_tests.ps1`): `0` analyzer issues, **85/85** tests passing, valid H.264 `.mp4` + `.webm`, all 6 PNG checkpoints verified via Vision QA (`100%` UI parity).
  - Live Release smoke & benchmark (`ARA_Assessment_Setup.exe`, 13.12 MB, SHA256 `1FD885A146CC8B8ECA7AF35B85761A875370541DFAA2CA18E2BDD210D3D391B9`): **1.76s** cold launch -> DOM ready, **0.031s / 6s** idle CPU (`<0.04%` total), flat handles (`632 -> 630`), flat RAM (`106 MB`), `0` orphaned WebView2 processes, live HKCU scrub + port 9222 closed + hostile `.env` ignored + single-instance mutex verified.
  - Independent Specialist Subagent Sign-Off: **Ruthless Pentest QA Auditor (Round 3)** = **`SHIP`** (30/30 fixed); **Windows & Flutter Performance Auditor (Round 2)** = **`PASS`** (13/13 verified).

---

## 2026-12-04 — Client/Server Extra Load Optimization, Official SEB Interop & 3-Layer Visual E2E Harness
- **Branch**: `perf/optimize-load-seb-and-agent-knowledge` (based on `cb3bc09`)
- **BEFORE**:
  - Windows WebView2 software texture fallback ran scalar `RGBA_to_BGRA_portable` pixel loops on 100% of x86-64 CPUs (because `/arch:AVX2` is intentionally omitted for Celeron safety), re-copied unchanged frames on Flutter overlay repaints (no `frame_dirty_`), and had no FPS cap (120–240Hz storms).
  - `in_app_webview.cpp` enabled CDP `Network.enable` unconditionally and `Fetch.enable` even when `useShouldOverrideUrlLoading == false`.
  - `custom_platform_view.dart` called full-widget `setState` on every cursor change and unthrottled hover `setCursorPos` IPC.
  - `WebViewScreen` rebuilt the entire `Scaffold`+`InAppWebView` on `AssessmentMode` changes, progress updates, and 1s watchdog ticks; decoded 544×544 `app_icon.png` without `cacheWidth`/`cacheHeight`; logged all JS `console.log` to disk in release builds.
  - `_handleKioskViolation` sent 2x duplicate `/Violation/record` POSTs per event (JS `fetch` + unconditional Dart `HttpClient` with fresh TLS handshake); fixed 800ms auto-retry caused thundering-herd storms; 1.5s Windows fallback aborted slow busy-server TLS handshakes.
  - Win32 200ms watchdog repeated 4 native FFI allocations + `OpenProcess` + `QueryFullProcessImageName` + `GetClassName` + `GetWindowText` 5x/sec while staying inside Word/PPT; `AssessmentDetector` wrote `localStorage` up to 5x every 2s; `FileLogger` flushed idle disks every 2s without size cap.
  - No structured SEB protocol interop (`seb://`/`sebs://`/`.seb`) or `.seb` plist parser inside Flutter, and no standardized `.agents/` + Visual E2E video harness.
- **Root Cause**: Unthrottled pixel-copy/IPC/widget-rebuild loops on the client combined with duplicate violation writes and synchronized retry storms under peak exam concurrency.
- **AFTER**:
  - Added universal x86-64 SSE2 SIMD `RGBA_to_BGRA_SSE2` (`swizzle.h`), `frame_dirty_` dirty-frame gating + 60 FPS cap (`texture_bridge.*`), gated CDP `Fetch.enable` & removed `Network.enable` (`in_app_webview.cpp`), localized `MouseCursor` `ValueNotifier` + 16ms hover coalescing + layout IPC dedup (`custom_platform_view.dart`).
  - Localized `WebViewScreen` loading/progress/error/mode rebuilds with `ValueNotifier` + `RepaintBoundary` + cached `UserScript`/`InAppWebViewSettings` + `cacheWidth`/`cacheHeight` + release console filtering + single-flight JS-first violation fallback with pooled `HttpClient` + exponential backoff with jitter + 3.5s Windows fallback grace.
  - Added reused `_pidBuffer` + allowed-HWND 10-tick re-verify cache (`kiosk_security_service.dart`), diffed `localStorage` + debounced `MutationObserver` + `document.hidden` skip + `onSebUrl` interception (`assessment_detector.dart`), and dirty-only 5s flush + 5 MB cap (`file_logger.dart`).
  - Documented factual SEB ecosystem finding (no official Flutter package; external SEB download rejected by product requirement so participants only ever install ONE standalone `ARA_Assessment_Setup.exe`).
  - Fixed `scripts/build_windows.ps1` post-Release cleanup to also delete `.dart_tool\flutter_build` so subsequent `fvm flutter run -d windows` (Debug) never hits stale `unpack_windows` stamps or missing `cpp_client_wrapper\*.cc`; also note canonical uppercase drive path (`E:\...`) is required on Windows so `flutter assemble` does not treat lowercase `e:\...` outputs as stale.
  - Verified live on BOTH compiled Release `ara_desktop.exe` (1.33s cold start, 157.7 MB RAM, ~1.6% CPU across hover+click+reload, 0 `console.log` spam) and `fvm flutter run -d windows` (0 exceptions, clean reload) with H.264 `.mp4` + `.webm` + Vision QA PNG checkpoints, plus built single standalone installer `build\windows\ARA_Assessment_Setup.exe` (13.16 MB).
  - Implemented mature `.agents/` knowledge/rules/skills and 3-layer automated testing + headless Visual E2E `.mp4`/`.webm` + PNG Vision QA (`scripts/testing/`, `test/helpers/ara_visual_e2e_recorder.dart`, `test/e2e/ara_ui_parity_visual_e2e_test.dart`).
- **Visual Parity**: 100% unchanged UI verified via automated checkpoint PNGs.

---

## 2026-11-17 — Safe Exam Browser Configuration (`cb3bc09`, `a264764`)
- Added `ARA_Assessment.seb` (`SEB_Win_3.7.0`, `startURL: https://ara-assessment.com/assess`, camera/mic enabled, screen capture disabled) and expanded `permittedProcesses` for Microsoft Word & PowerPoint on both Windows (`os=1`) and macOS (`os=0`).

---

## 2026-11-16 — Fast WebView2 Env, Native JS Dialogs & ShellExecute Office Launch (`cfd4b53`, v1.0.7+8)
- Removed slow WebView2 startup args causing startup hangs, added native Flutter dialogs for `window.alert`/`confirm`/`prompt`, and switched Windows Office launch to Win32 `shellOpen` MethodChannel.

---

## 2026-11-14 — Cross-GPU Blank WebView Fix, Force Kamera & macOS Build Automation (`8c86ee7`, `46e6bfa`, `fa711ae`, `1f1c250`, v1.0.3–v1.0.6)
- Enabled `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` (without `/arch:AVX2`) to fix hybrid Intel+NVIDIA Optimus black/blank WebView2 screens.
- Added in-app `Force Kamera` button + Windows registry camera privacy repair + device selector.
- Automated macOS universal `.pkg` release script (`build_and_upload_macos.sh`) with Keychain GitHub token and aligned `MACOSX_DEPLOYMENT_TARGET` to `10.14`.

---

## 2026-11-07 to 2026-11-13 — Initial Load Race Fix, Universal Popups & Production URL (`fe84329`, `b00b74c`, `51cac97`, v1.0.1–v1.0.2)
- Disabled `useShouldOverrideUrlLoading` on Windows to eliminate CDP `Fetch.requestPaused` initial load deadlocks.
- Hardcoded production target URL (`https://ara-assessment.com/assess`), fixed Debug/Release `flutter_windows.dll` CMake sync, and implemented in-app popup windows (`onCreateWindow`).
