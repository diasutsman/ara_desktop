# AGENTS.md — ARA Assessment Desktop & Mobile (`ara_desktop`)

## Mandatory Agent Instructions & Skills Workflow

- Always read `AGENTS.md` and `CONTEXT.md` before starting repository work and treat them as the primary repository instruction source.
- Always proactively inspect `.agents/rules/` and `.agents/skills/` before starting any task, and automatically load every skill whose description matches the task without waiting to be asked.
- **Strict Scope & 100% Visual UI Parity**: Touch ONLY the minimal files required for the stated task (plus tests and knowledge sync). NEVER alter existing UI layout, colors (`#2B2B2B`, `#1E1E1E`, `#00AEF0`, `#00E5FF`), top-bar height (`30px` desktop / `44px` mobile), buttons (`Utilities`, `Refresh`, `Force Kamera`), or loading/error overlays unless UI changes are explicitly requested.
- **Mandatory Remote `main` Sync & Feature Branch Workflow**: Before making feature or bugfix edits, fetch `origin/main`, update local `main`, create/switch to a dedicated branch (`feat/<topic>`, `fix/<topic>`, `perf/<topic>`), and merge `main` into it. Never auto-commit or auto-push unless explicitly commanded by the user.
- **Mandatory 3-Layer Automated Verification Gate (`scripts/testing/run_all_tests.ps1`)**: After EVERY feature or bugfix, add/update tests and pass all 3 layers:
  1. Static analysis (`fvm flutter analyze` — `0` issues).
  2. Layer 1 & 2: Unit + Integration tests (`fvm flutter test --no-pub`).
  3. Layer 3: Automated Flutter Visual E2E + Dual Video (`.mp4` H.264 `yuv420p` + `.webm`) + Multimodal PNG checkpoint vision audit (`read_file`) via `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1`.
- **Mandatory Change Impact & Side-Effect Reasoning**: Run a line-by-line `git diff` audit before delivery and include a `### Audit Dampak & Side-Effect (Change Impact Reasoning)` section in every code-change reply.
- **Mandatory Continuous Self-Improving Knowledge Protocol (`OBSERVE -> INSPECT -> AMEND -> EVALUATE`)**: After every feature, bugfix, or architectural discovery, append `BEFORE`/`AFTER` to `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`, update the owning skill + `CONTEXT.md` + `KNOWLEDGE.md` + `AGENTS.md`, add protective inline comments (`// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/...): ...`), and save a secret-free summary to `secondbrain`.
- **Mandatory Step-by-Step Manual Testing Handover**: Even after 100% automated 3-layer + video E2E passes, always provide concrete step-by-step manual testing steps and remind the user to verify manually before merging/releasing.

---

## Active Enforcement Rules (`.agents/rules/`)

- `.agents/rules/strict-scope-and-zero-unsolicited-changes.md` — Minimal surgical scope ("jangan nyenggol fitur lain") & 100% UI visual parity.
- `.agents/rules/mandatory-3-layer-automated-testing-and-video.md` — Mandatory `Unit + Integration + Visual Flutter E2E (.mp4/.webm + PNG Vision QA)` gate.
- `.agents/rules/change-impact-reasoning.md` — Pre-edit & line-by-line `git diff` side-effect audit across platforms (Windows/macOS/Android/iOS).
- `.agents/rules/self-improving-knowledge-maintenance.md` — Closed-loop `OBSERVE -> INSPECT -> AMEND -> EVALUATE` knowledge evolution.
- `.agents/rules/mandatory-manual-testing-step-by-step-handover.md` — Numbered manual testing guide & pre-merge reminder.
- `.agents/rules/flutter_desktop_kiosk.md` — Cross-platform Desktop/Mobile kiosk, Office integration, macOS Spaces lockdown, & Windows multi-drive Gradle env.
- `.agents/rules/flutter_windows_kiosk.md` — Win32 `WH_KEYBOARD_LL`, `WS_SYSMENU`, ASFW foreground takeover, `explorer.exe` class filtering, & UWP minimization.
- `.agents/rules/ara_desktop_native_runner_rules.md` — C++ runner header integrity & Win32 window-lock invariants.
- `.agents/rules/flutter_desktop_window_manager.md` — Startup `isFullScreen()` check & native caption preservation.

---

## Domain & Engineering Skill Routing Table (`.agents/skills/`)

- **Repository Atlas & Bugfix Ledger**: `.agents/skills/ara-desktop-repo-knowledge/SKILL.md` (+ `references/chronological-bugfix-and-commit-ledger.md`).
- **Performance, WebView2 C++ Texture Pipeline, & Server Load Protection**: `.agents/skills/ara-flutter-performance-and-webview2/SKILL.md`.
- **Safe Exam Browser (SEB) Interoperability (`seb://`/`sebs://`/`ARA_Assessment.seb`)**: `.agents/skills/ara-seb-integration/SKILL.md`.
- **Fast Flutter Automated E2E + Dual `.mp4`/`.webm` Video & Vision QA**: `.agents/skills/ara-flutter-e2e-video/SKILL.md`.
- **Android Multi-Partition Gradle & AGP Build Troubleshooting**: `.agents/skills/flutter-android-build-doctor/SKILL.md`.
- **Closed-Loop Skill Maintenance**: `.agents/skills/self-improving-skill-loop/SKILL.md`.
- **Definition of Done & Manual Handover**: `.agents/skills/definition-of-done/SKILL.md`, `.agents/skills/manual-testing-handover/SKILL.md`.

---

## Critical Architectural Invariants (NEVER Regress)

1. **Production URL & Loading Branding**: Default production URL is `https://ara-assessment.com/assess` (enforced in `kReleaseMode`); loading overlay MUST display **`ARA Assessment`** (never `ARA Mobile`).
2. **Windows WebView2 Blank-Screen & CPU Safety**:
   - Keep `FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK ON` in `packages/flutter_inappwebview_windows/windows/CMakeLists.txt` WITHOUT `/arch:AVX2` (prevents Optimus cross-GPU blank `#2B2B2B` screens and Celeron/Pentium crashes).
   - Keep **SSE2 SIMD `RGBA_to_BGRA_SSE2`** (`swizzle.h`), **`frame_dirty_` skip** (`texture_bridge_fallback.cc`), **60 FPS cap** (`texture_bridge.cc`), and **CDP gating** (no unconditional `Network.enable`; `Fetch.enable` only when `useShouldOverrideUrlLoading == true` in `in_app_webview.cpp`).
   - Keep default WebView2 environment (`WEBVIEW2_USER_DATA_FOLDER` set in `windows/runner/main.cpp` to `%LOCALAPPDATA%\ARA Assessment\WebView2_v2`; never recreate the hanging custom Dart `WebViewEnvironment`).
3. **Zero Full-Tree Rebuilds & Zero Server Retry Storms (`lib/ui/webview_screen.dart`)**:
   - Keep loading/progress/elapsed/error state in localized `ValueNotifier`s, scope `ValueListenableBuilder<AssessmentMode>` strictly to the top bar, isolate `InAppWebView` inside `RepaintBoundary` with cached settings/scripts, and keep `cacheWidth`/`cacheHeight` on `Image.asset`.
   - Never fire duplicate `/Violation/record` POSTs: direct Dart HTTP POST runs ONLY as fallback when JS bridge fails or app is paused.
   - Use exponential backoff + randomized jitter (`WebViewScreen.computeAutoRetryDelay`) on navigation retries and keep the Windows missing-`onLoadStart` safety timer at `>= 3500ms`.
4. **Proctoring Watchdog & Fast-Path Safety (`lib/services/kiosk_security_service.dart`)**:
   - `DEV_MODE=true` MUST keep the 200ms watchdog active (`DEV_BYPASS_LOCKDOWN=false`, `DEV_RECORD_VIOLATIONS=true`).
   - Fast-path allowed-`(HWND, PID, AssessmentMode)` caching re-verifies every 10 ticks (2s) and resets immediately on mode change or block event.
5. **Single Standalone Installer `.exe` (No External SEB Download)**:
   - There is NO official SEB Flutter package on `pub.dev` or official Android SEB app. Do NOT add external SEB launcher dependencies that force users to download Safe Exam Browser; participants must only install our single standalone `ARA_Assessment_Setup.exe` (all kiosk/proctoring runs natively inside `ara_desktop`).
6. **Platform Parity & Multi-Partition Windows Env**:
   - Guard platform-specific logic (`Platform.isWindows`, `Platform.isMacOS`, `_isMobile`) cleanly; macOS starts in Normal mode (never Always-On Kiosk) with `.normal` window level so native sheets/alerts never bury behind the window.
   - On multi-partition Windows workstations with tight `C:` space, set `GRADLE_USER_HOME=D:\Gradle`, `TEMP=E:\Temp`, `TMP=E:\Temp` for Android Gradle builds.
