# GEMINI.md — ARA Assessment Desktop & Mobile (`ara_desktop`)

> Synchronized workspace entrypoint for Antigravity / Gemini agents. Authoritative details live in `AGENTS.md`, `CONTEXT.md`, `KNOWLEDGE.md`, `.agents/rules/`, and `.agents/skills/`.

## Mandatory Workspace Workflow

1. **Proactive Rules & Skills Loading**: Load `.agents/rules/*.md` and matching `.agents/skills/*/SKILL.md` automatically before coding (`ara-desktop-repo-knowledge`, `ara-flutter-performance-and-webview2`, `ara-seb-integration`, `ara-flutter-e2e-video`, `flutter-android-build-doctor`, `self-improving-skill-loop`, `definition-of-done`, `manual-testing-handover`).
2. **Zero Unsolicited Changes & 100% Visual Parity**: Never touch unrelated features or alter visible UI chrome (`Utilities`, `Refresh`, `Force Kamera`, `ARA Assessment` loading screen, `MODE UJIAN AKTIF` badge, colors, sizes) unless explicitly instructed.
3. **Mandatory 3-Layer Automated Testing + Dual Video + Vision QA**:
   - Run `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` silently in headless visual mode (`0` analyzer issues, `100%` Unit + Integration + Visual E2E pass, verified H.264 `.mp4` + `.webm`, and visual PNG inspection via `read_file`).
4. **Windows WebView2, Release Security & Server Load Invariants**:
   - Preserve **Direct Native Child HWND (`FLUTTER_WEBVIEW_WINDOWS_USE_NATIVE_HWND ON`)**, gated `AddWebResourceRequestedFilter`/CDP, native `ExecuteScript`, Release C++ console filtering, 19-token cleanup (`in_app_webview.cpp`), off-UI-thread `shellOpen`/camera threads (`kiosk_hook.cpp`), and DLL/HKCU/env scrubbing (`main.cpp`).
   - Preserve Release hardening (zero `.env` bundled, compile-time PBKDF2-HMAC-SHA256 `Isolate.run` PIN gate on `Ctrl+Shift+Alt+F12`, strict HTTPS portal/scheme allowlist, anchored `_essayWhitelist` paths, UIPI-aware async watchdog, non-blocking `Force Kamera`).
   - Preserve localized `ValueNotifier`s + `RepaintBoundary` + Frame-1 WebView mount in `WebViewScreen`, cached-HWND watchdog in `KioskSecurityService`, deduplicated `AssessmentDetector`, on-demand `FileLogger`, single-flight violation fallback, and cancellable jittered retry backoff.
5. **Continuous Self-Improvement & Manual Handover**:
   - Execute `OBSERVE -> INSPECT -> AMEND -> EVALUATE` (update ledger, skills, `CONTEXT.md`, `KNOWLEDGE.md`, `AGENTS.md`, `secondbrain`) after every task.
   - Always include `### Audit Dampak & Side-Effect (Change Impact Reasoning)` and step-by-step manual testing instructions before finishing.
