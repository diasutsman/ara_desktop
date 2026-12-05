---
name: ara-flutter-performance-and-webview2
description: Architecture, invariants, and performance guardrails for ARA Assessment Flutter UI, vendored Windows WebView2 plugin (SSE2 swizzle, frame_dirty, 60 FPS cap, CDP gating), kiosk watchdog caching, and peak-load exam server resilience.
---

# ARA Flutter Performance & WebView2 Optimization Playbook

Use this skill whenever editing `lib/ui/webview_screen.dart`, `lib/services/kiosk_security_service.dart`, `lib/services/assessment_detector.dart`, `lib/services/file_logger.dart`, or the vendored `packages/flutter_inappwebview_windows/` plugin.

---

## 1. Visual Parity Invariant (NON-NEGOTIABLE)

Every performance optimization in `ara_desktop` MUST preserve 100% pixel-identical UI:
- Desktop top bar: `height: 30`, `#2B2B2B` background, `Utilities`, `Refresh`, `Force Kamera`, and right-aligned `MODE UJIAN AKTIF` badge when in exam mode.
- Mobile top bar: `height: 44`, `#2B2B2B` background, `ARA Assessment` title + icon, Refresh, Force Kamera, Utilities, `EXAM` badge.
- Overlays: Branded `ARA Assessment` loading overlay (`Memuat portal asesmen...`), offline/error overlay (`Gagal Membuka Halaman ARA Assessment`), security violation alert banner, Supervisor Dialog, Force Kamera dialog.

---

## 2. Client-Side Hot Paths & Invariants (DO NOT REGRESS)

### A. Vendored `packages/flutter_inappwebview_windows` C++ Render Pipeline
- **Why texture fallback stays ON**: `windows/CMakeLists.txt` intentionally keeps `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` without `/arch:AVX2` so hybrid Intel+NVIDIA Optimus laptops do not blank-screen and non-AVX2 Celeron/Pentium laptops do not crash with `STATUS_ILLEGAL_INSTRUCTION`.
- **SSE2 SIMD Swizzle (`swizzle.h`)**: `RGBA_to_BGRA_SSE2` uses `<emmintrin.h>` (universal on every x86-64 CPU since 2003, no `/arch:AVX2` needed) to convert 8/4 pixels per iteration (~4x faster than scalar portable fallback). Keep `info.has_sse2()` dispatch ahead of `RGBA_to_BGRA_portable`.
- **Dirty-Frame Gating (`texture_bridge.h`, `texture_bridge.cc`, `texture_bridge_fallback.cc`)**: `frame_dirty_` is set only in `OnFrameArrived` and cleared after `CopyPixelBuffer` copies a frame. Do NOT remove this check — otherwise Flutter overlay repaints (progress bar, hover states, banners) trigger redundant full-frame D3D11 `CopyResource` + `Map` + CPU swizzle on unchanged pixels.
- **60 FPS Capture Cap (`texture_bridge.cc`)**: Default `frame_duration_ = FrameDuration(1000.0 / 60.0)` prevents 120–240Hz displays from saturating CPU/GPU readback bandwidth on exam portals.
- **CDP Gating (`in_app_webview.cpp`)**:
  - Do NOT call `Network.enable` unconditionally (buffers every HTTP request/response over DevTools IPC).
  - Gate `Fetch.enable` behind `if (settings && settings->useShouldOverrideUrlLoading)` so Windows (`useShouldOverrideUrlLoading: false`) does not pause every `Document` navigation for JSON parse + `Fetch.continueRequest`.
  - Keep `put_IsStatusBarEnabled(FALSE)` and `ICoreWebView2Settings6::put_IsSwipeNavigationEnabled(FALSE)` enabled.

### B. Dart PlatformView Cursor & Pointer IPC (`custom_platform_view.dart`)
- **Cursor updates**: Must use localized `ValueNotifier<MouseCursor>` + `ValueListenableBuilder` around `MouseRegion`, NEVER full-widget `setState(() => _cursor = cursor)`.
- **Hover throttling**: Coalesce `setCursorPos` hover IPC at ~60Hz (16ms interval) while flushing immediately on `onPointerDown` so clicks and drags stay pixel-accurate.
- **Layout IPC dedup**: Skip duplicate `setSize` / `setPosition` platform calls when cached dimensions/offsets/scale have not changed.

### C. `WebViewScreen` Widget Rebuild & Memory Boundaries (`lib/ui/webview_screen.dart`)
- **Localized `ValueNotifier`s**: `_isLoadingNotifier`, `_loadProgressNotifier`, `_loadingElapsedSecondsNotifier`, `_hasErrorNotifier`, `_errorMessageNotifier` must stay scoped to `AnimatedBuilder` overlays (`_loadingOverlayListenable`, `_errorOverlayListenable`). NEVER call full-screen `setState` on `onProgressChanged` or 1s watchdog ticks.
- **`AssessmentMode` Scoping**: Wrap ONLY the top bar in `ValueListenableBuilder<AssessmentMode>` (`_kioskService.modeNotifier`), never the entire `Scaffold` or `InAppWebView`.
- **`RepaintBoundary` & Cached Config**: Isolate `_buildMainWebView()` in `RepaintBoundary` and cache `_cachedInitialUserScripts` / `_cachedInitialSettings` via `_ensureCachedWebViewConfig()`.
- **Image Decoding**: Always set `cacheWidth`/`cacheHeight` (`144x144` loading overlay, `66x66` mobile top bar) on `assets/icon/app_icon.png` (544×544 source) to avoid oversized RGBA texture allocations.
- **Console Log Filtering**: Keep `WebViewScreen.shouldLogWebViewConsole` active so production release builds only persist `ERROR`/`WARNING` WebView console messages to `FileLogger`.

### D. Kiosk Watchdog, JS Detector, & Disk Logger
- **Win32 Watchdog Cache (`kiosk_security_service.dart`)**: Reuse `_pidBuffer` (`calloc<DWORD>()`, freed in `dispose()`) and keep the allowed-`(HWND, PID, AssessmentMode)` fast-path cache with 10-tick (2s) defense-in-depth re-verification (`canSkipCachedAllowedWindow` / `recordAllowedWindowCache` / `resetWatchdogCache`).
- **JS Detector (`assessment_detector.dart`)**: Keep `setStorageIfChanged` (diffed `localStorage.setItem`), debounced `MutationObserver` + `hashchange`/`popstate`, `document.hidden` skip, and 4s fallback interval.
- **Disk Logger (`file_logger.dart`)**: Keep dirty-only 5s flush (`_hasPendingWrites`) and `maxDailyLogBytes` (5 MB) cap.

---

## 3. Peak-Concurrency Exam Server Load Resilience

1. **Zero Duplicate `/Violation/record` POSTs**:
   - `_handleKioskViolation` uses the in-page JS bridge FIRST and checks `WebViewScreen.shouldSendDirectViolationFallback(jsBridgeSucceeded, isAppPaused)` before issuing a direct Dart `HttpClient` POST.
   - Reuse pooled `_violationHttpClient` (closed in `dispose()`) instead of opening a fresh TLS handshake per violation.
2. **No Thundering-Herd Retry Storms**:
   - Use `WebViewScreen.computeAutoRetryDelay(attempt, jitterFraction)` (Attempt 1: 1.5s–3.0s; Attempt 2: 3.5s–6.0s randomized jitter) instead of fixed 800ms retries.
3. **Graceful Slow-Server Initial Load**:
   - Windows missing-`onLoadStart` fallback waits `3500ms` (not `1500ms`) so busy-server TLS/TTFB handshakes are not aborted and restarted mid-flight.
   - Watchdog DOM probing only fires every 2nd tick (every 2s) once elapsed >= 6s.

---

## 4. Verification Checklist

Run `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` and verify:
- `test/performance_optimization_test.dart` passes 100%.
- `test/e2e/ara_ui_parity_visual_e2e_test.dart` confirms **0 extra WebView rebuilds** across mode transitions, loading/error toggles, and security alerts, with 100% identical visual checkpoints.
- `fvm flutter build windows --release` compiles C++ plugin changes cleanly with zero errors.
