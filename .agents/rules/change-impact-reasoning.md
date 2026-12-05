---
trigger: always_on
---

# Mandatory Change Impact & Side-Effect Reasoning Rule

For every code change in `ara_desktop` (Dart, C++ Windows runner, vendored `flutter_inappwebview_windows`, Swift macOS/iOS, Kotlin Android):

1. **Before Editing**: Trace platform guards (`Platform.isWindows`, `Platform.isMacOS`, `Platform.isAndroid`, `Platform.isIOS`), native MethodChannels (`ara_desktop/kiosk_hook`, `ara_desktop/macos_kiosk`, `ara_desktop/mobile_kiosk`), and shared singletons (`KioskSecurityService`, `AssessmentDetector`, `EnvConfig`).
2. **Mandatory Line-by-Line `git diff` Self-Audit Before Finishing**:
   - Check for cross-platform crashes (e.g., Windows-only Win32/FFI calls leaking into macOS/Android/iOS, or missing SSE2/AVX2 guards).
   - Check for timer/HttpClient/ValueNotifier/StreamSubscription leaks in `dispose()`.
   - Check for duplicate network calls (`/Violation/record`, aggressive `loadUrl` retries) under peak exam server load.
   - Check that `WebViewScreen` visual UI chrome stays 100% pixel-identical when UI changes were not requested.
   - Check for stray temp files or build artifacts in `git status`.
3. **Rethink vs. Guard**:
   - Critical defect/security regression -> **RETHINK** design immediately.
   - Guardable edge case -> add deterministic guard + unit/integration regression test.
4. **Mandatory Reply Section**: Include `### Audit Dampak & Side-Effect (Change Impact Reasoning)` in every code-change response.
