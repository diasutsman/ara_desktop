---
name: ara-seb-integration
description: Factual Safe Exam Browser (SEB) ecosystem knowledge and architectural decision: ARA Assessment stays 100% self-contained in ONE standalone installer .exe with ZERO external SEB download required.
---

# Safe Exam Browser (SEB) Policy & Architectural Decision (`ara_desktop`)

Use this skill whenever someone asks about integrating Safe Exam Browser (SEB) into `ara_desktop`.

---

## 1. Verified Ecosystem Facts

- **No official SEB Flutter package exists** on `pub.dev` or GitHub.
- Official Safe Exam Browser (ETH Zurich / `SafeExamBrowser`) only ships standalone native OS kiosk apps (`seb-win-refactoring`, `seb-mac`, `seb-ios`), with **no official Android app**.
- Any real SEB protocol handoff (`seb://`/`sebs://`) requires the end user to separately download and install Safe Exam Browser on their machine.

---

## 2. Hard Product Decision (DO NOT ADD EXTERNAL SEB DEPENDENCY)

- **Single Standalone `.exe` Only**: End users MUST ONLY install **one** installer (`ARA_Assessment_Setup.exe` built via `scripts/build_windows.ps1`).
- **NEVER** add runtime dependencies or UI handoffs that require participants to download or install Safe Exam Browser separately.
- All exam lockdown, process watchdogs, keyboard hooks, Word/PowerPoint allowance, camera/mic enforcement, and WebView2 performance optimizations live **directly inside `ara_desktop`** itself.
- Keep the existing `ARA_Assessment.seb` profile at repo root untouched for any external ops team that manually imports it, but do not wire external SEB launcher code into Flutter Dart runtime.
