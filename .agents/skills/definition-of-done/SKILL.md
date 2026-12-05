---
name: definition-of-done
description: Complete Definition of Done verification checklist enforced before handing off any ara_desktop feature, optimization, or bugfix for manual testing or release.
---

# Definition of Done (`ara_desktop`)

No task in `ara_desktop` is considered complete until every applicable gate below passes with concrete evidence:

1. **Branch Sync & Scope Discipline**
   - Latest `origin/main` fetched and merged into the active feature/bugfix branch before editing.
   - `git diff` touches ONLY files directly required by the task; zero unsolicited UI redesigns or unrelated refactors.
2. **Static Analysis (Zero Issues in App Code)**
   - `fvm flutter analyze lib test` exits `0` with `No issues found!`.
   - Any modified Dart file inside `packages/flutter_inappwebview_windows/lib/` has zero new errors or warnings introduced by the change.
3. **Layer 1 & 2 Automated Tests (Unit + Widget/Integration)**
   - `fvm flutter test --no-pub` passes 100% (all pre-existing + new regression tests).
4. **Layer 3 Automated Visual E2E + Dual Video + Vision QA**
   - `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` passes 100% headlessly (zero focus-stealing popups).
   - Valid H.264 `.mp4` (`yuv420p`, `duration_s > 0`) and `.webm` verified via `ffprobe`.
   - Every captured checkpoint PNG inside `e2e_videos/.../*_checkpoints/` visually inspected via `read_file` with crisp typography (no Ahem boxes) and 100% UI parity.
5. **Native Compile Check (Whenever Native C++/Swift/Kotlin/Plugin Files Change)**
   - Windows C++/CMake edits: `fvm flutter build windows --release` compiles cleanly with zero errors.
   - Android Gradle/Kotlin edits: check `flutter-android-build-doctor` and verify Gradle compile.
6. **Knowledge & Memory Sync**
   - Relevant `.agents/skills/` and chronological ledger updated; `secondbrain` memory recorded (zero secrets).
7. **Handover Output**
   - Includes `### Audit Dampak & Side-Effect (Change Impact Reasoning)`.
   - Includes a numbered **Step-by-Step Manual Testing Handover** (`manual-testing-handover` skill).
   - Does NOT auto-commit or auto-push unless explicitly instructed by the user.
