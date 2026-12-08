---
name: ara-flutter-performance-and-webview2
description: Architecture, invariants, and performance guardrails for ARA Assessment Flutter UI, vendored Windows WebView2 plugin (Direct Native Child HWND, gated WebResourceRequested/CDP, native ExecuteScript, async Win32 threads), kiosk watchdog UIPI backoff & caching, and peak-load exam server resilience.
---

# ARA Flutter Performance & WebView2 Optimization Playbook

Use this skill whenever editing `lib/ui/webview_screen.dart`, `lib/services/kiosk_security_service.dart`, `lib/services/assessment_detector.dart`, `lib/services/file_logger.dart`, `lib/services/supervisor_auth_service.dart`, `windows/runner/kiosk_hook.cpp`, or the vendored `packages/flutter_inappwebview_windows/` plugin.

---

## 1. Visual Parity Invariant (NON-NEGOTIABLE)

Every performance optimization in `ara_desktop` MUST preserve 100% pixel-identical UI:
- Desktop top bar: `height: 30`, `#2B2B2B` background, `Utilities` (native Win32 dark `TrackPopupMenuEx` on live Windows HWND), `Refresh`, `Force Kamera`, and right-aligned `MODE UJIAN AKTIF` badge when in exam mode.
- Mobile top bar: `height: 44`, `#2B2B2B` background, `ARA Assessment` title + icon, Refresh, Force Kamera, Utilities, `EXAM` badge.
- Overlays: Branded `ARA Assessment` loading overlay (`Memuat portal asesmen...`), offline/error overlay (`Gagal Membuka Halaman ARA Assessment`), elevated-window privacy curtain (`Sesi Ujian Dijeda Sementara`), security violation alert banner, Supervisor PIN/Panel dialog, Force Kamera dialog.

---

## 2. Client-Side Hot Paths & Invariants (DO NOT REGRESS)

### A. Vendored `packages/flutter_inappwebview_windows` Direct Native Child HWND Pipeline
- **Why Direct Native Child HWND stays ON**: `windows/CMakeLists.txt` MUST keep `FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON` (and `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK OFF`). WebView2 renders directly inside its own Win32 child HWND hosted by `CustomPlatformView` with **ZERO** D3D11/DXGI/DirectComposition/GraphicsCapture/CPU pixel-copy overhead (`d3d11.dll`, `dxgi.dll`, `dcomp.dll` are completely absent from `flutter_inappwebview_windows_plugin.dll`). This works smoothly across Optimus dual-GPU laptops, VMs (WARP software renderer), Remote Desktop (RDP), and nonstop live webcam previews (`<0.04%` idle CPU).
- **Native Overlay Coordination (`custom_platform_view.{cc,dart}`)**: Hide native child HWND(s) via `CustomPlatformViewController.setAllViewsVisible(false)` when Flutter overlays/dialogs open (`_syncWindowsWebViewVisibility()`), and track nested popups via `_popupViewIds` stack so overlays never clip under the child HWND. Skip `setNativeBounds` when geometry is unchanged and coalesce `_scheduleBoundsSync` per frame.
- **`WM_WINDOWPOSCHANGED` Only (`in_app_webview_manager.cpp`)**: Do NOT hook `WM_MOVE`; only call `notifyParentWindowPositionChanged()` on `WM_WINDOWPOSCHANGED` when `(wp->flags & SWP_NOMOVE) == 0`.
- **WebResourceRequested & CDP Gating (`in_app_webview.cpp`)**:
  - Gate `AddWebResourceRequestedFilter(L"*", ALL)` + `add_WebResourceRequested` strictly inside `if (settings && settings->useShouldInterceptRequest)` so normal exam page loads suffer ZERO per-resource COM deferrals or header copies.
  - Do NOT call `Network.enable` unconditionally; gate `Fetch.enable` + `Fetch.requestPaused` behind `useShouldOverrideUrlLoading`.
  - Default page-world `evaluateJavascript` MUST use native `webView->ExecuteScript(...)` (passing `nullptr` callback when `!completionHandler`), bypassing CDP `Runtime.evaluate`.
  - In `Runtime.consoleAPICalled`, drop `log`/`debug`/`info` in C++ BEFORE args serialization & Flutter IPC in Release (`#ifdef NDEBUG`), use non-throwing `nlohmann::json::parse(..., nullptr, false)`, and guard every async COM callback with `alive_` + revoke all 19 `EventRegistrationToken`s in `~InAppWebView()`.
  - Cache `grantedPermissionOrigins_`, skip header iteration in `NavigationStarting` when `!useShouldOverrideUrlLoading`, and bound `navigationActions_` (`size() > 16`).

### B. Native Win32 Runner & Off-UI-Thread Execution (`windows/runner/kiosk_hook.cpp`, `main.cpp`)
- **NEVER block the Win32 UI thread (`WH_KEYBOARD_LL` 300ms unhook hazard)**: `shellOpen` (via `WM_APP_SHELL_OPEN_RESULT` + `g_pendingShellOpenResults`) and `openWindowsCameraSettings` MUST run on background `std::thread`s with `CoInitializeEx`/`CoUninitialize`.
- **Cache Dynamic Win32 Procs & Avoid Registry Churn**: Cache `uxtheme.dll` procs in static `GetUxThemeProcs()` (zero `LoadLibraryExW` refcount leaks), read-before-write in `WriteRegAllowString`, guard `std::cout` with `#ifndef NDEBUG`, and keep `dwmapi.dll`/`uxtheme.dll` strictly dynamic via `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_SYSTEM32)`.

### C. `WebViewScreen` Widget Rebuild, Startup & Crypto Boundaries (`lib/ui/webview_screen.dart`, `supervisor_auth_service.dart`)
- **Frame-1 WebView Mount**: Keep `_isWebViewEnvReady = true` on startup so Windows `InAppWebView` mounts immediately on Frame 1 (`1.76s` cold launch -> DOM ready) without waiting on a redundant async env probe.
- **Localized `ValueNotifier`s**: Keep loading/progress/elapsed/error state scoped to dedicated listenables (`_topProgressListenable` with `_isLoadingNotifier` + `_loadProgressNotifier` only; `_loadingOverlayListenable`; `_errorOverlayListenable`) and scope `ValueListenableBuilder<AssessmentMode>` strictly to the top bar.
- **`RepaintBoundary`, Cached Config & Image Bounds**: Isolate `_buildMainWebView()` in `RepaintBoundary`, cache `_cachedInitialUserScripts`/`_cachedInitialSettings`, keep `cacheWidth`/`cacheHeight` (`144x144`, `66x66`) on `app_icon.png`, and cancel `_autoRetryTimer` in `_reloadOrLoadTargetUrl()` and `dispose()`.
- **Async PBKDF2-HMAC-SHA256 (`supervisor_auth_service.dart`)**: Offload `verifyPinAsync()` (`iterations > 5000`, i.e., 100k production PBKDF2) to `Isolate.run(...)` with preallocated `_sha256Fixed96` scratch buffers so PIN verification never stalls Flutter UI or `WH_KEYBOARD_LL`.

### D. Kiosk Watchdog, JS Detector, & Disk Logger
- **Win32 Watchdog (`kiosk_security_service.dart`)**: Reuse `_pidBuffer` (`calloc<DWORD>()`), keep allowed-`(HWND, PID, Mode)` 10-tick cache, fetch `windowTitle` and `_isWindowOwnedByOwnProcess` lazily, and use native UIPI token-elevation detection + async `ShowWindowAsync`/`SendMessageTimeoutW` (immediate latch + 30s heartbeat + privacy curtain for elevated windows; bounded 1.5s retry cooldown for non-elevated windows).
- **JS Detector (`assessment_detector.dart`)**: Deduplicate `evaluateUrl` by `(_lastEvaluatedUrl, _lastEvaluatedMode)`, guard `history.pushState` (`__araGuard`), keep diffed `localStorage.setItem`, debounced `MutationObserver`, `document.hidden` skip, 12s fallback interval, and one-shot `notifyDomReady()`.
- **Disk Logger (`file_logger.dart`)**: Skip `original()` (`debugPrintThrottled`) in `kReleaseMode`, use an on-demand one-shot `Timer` (`_scheduleFlush()`) for zero idle wakeups, and keep `maxDailyLogBytes` (5 MB) cap.

---

## 3. Peak-Concurrency Exam Server Load Resilience

1. **Zero Duplicate `/Violation/record` POSTs**: JS-bridge-first single-flight fallback (`shouldSendDirectViolationFallback`) with pooled `_violationHttpClient`.
2. **No Thundering-Herd Retry Storms**: Exponential backoff + randomized jitter (`WebViewScreen.computeAutoRetryDelay`) with cancellable `_autoRetryTimer`.
3. **Graceful Slow-Server Initial Load**: Windows missing-`onLoadStart` fallback waits `>= 3500ms`; watchdog DOM probe runs every 2s once elapsed >= 6s.

---

## 4. Verification Checklist

Run `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` and verify:
- `0` analyzer issues and all Unit + Integration tests (`performance_optimization_test.dart`, `security_hardening_test.dart`, etc.) pass 100%.
- `test/e2e/ara_ui_parity_visual_e2e_test.dart` confirms **0 extra WebView rebuilds** with 100% identical visual checkpoints.
- `scripts/build_windows.ps1` builds Release cleanly with ZERO `d3d11.dll`/`dxgi.dll`/`dcomp.dll` imports in `flutter_inappwebview_windows_plugin.dll` and zero `.env` in `Release\data\flutter_assets\`.
