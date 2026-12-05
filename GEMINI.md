# GEMINI.md — ARA Assessment Desktop & Mobile (`ara_desktop`)

> Synchronized workspace entrypoint for Antigravity / Gemini agents. Authoritative details live in `AGENTS.md`, `CONTEXT.md`, `KNOWLEDGE.md`, `.agents/rules/`, and `.agents/skills/`.

## Mandatory Workspace Workflow

1. **Proactive Rules & Skills Loading**: Load `.agents/rules/*.md` and matching `.agents/skills/*/SKILL.md` automatically before coding (`ara-desktop-repo-knowledge`, `ara-flutter-performance-and-webview2`, `ara-seb-integration`, `ara-flutter-e2e-video`, `flutter-android-build-doctor`, `self-improving-skill-loop`, `definition-of-done`, `manual-testing-handover`).
2. **Zero Unsolicited Changes & 100% Visual Parity**: Never touch unrelated features or alter visible UI chrome (`Utilities`, `Refresh`, `Force Kamera`, `ARA Assessment` loading screen, `MODE UJIAN AKTIF` badge, colors, sizes) unless explicitly instructed.
3. **Mandatory 3-Layer Automated Testing + Dual Video + Vision QA**:
   - Run `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` silently in headless visual mode (`0` analyzer issues, `100%` Unit + Integration + Visual E2E pass, verified H.264 `.mp4` + `.webm`, and visual PNG inspection via `read_file`).
4. **Windows WebView2 & Server Load Invariants**:
   - Preserve `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` + SSE2 `RGBA_to_BGRA_SSE2` + `frame_dirty_` + 60 FPS cap + CDP gating (`in_app_webview.cpp`) + `CustomPlatformView` cursor/geometry caching.
   - Preserve localized `ValueNotifier`s + `RepaintBoundary` in `WebViewScreen`, cached-HWND watchdog in `KioskSecurityService`, diffed `localStorage` in `AssessmentDetector`, single-flight violation fallback, and jittered retry backoff.
5. **Continuous Self-Improvement & Manual Handover**:
   - Execute `OBSERVE -> INSPECT -> AMEND -> EVALUATE` (update ledger, skills, `CONTEXT.md`, `KNOWLEDGE.md`, `AGENTS.md`, `secondbrain`) after every task.
   - Always include `### Audit Dampak & Side-Effect (Change Impact Reasoning)` and step-by-step manual testing instructions before finishing.
