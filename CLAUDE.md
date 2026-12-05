# CLAUDE.md — ARA Assessment Desktop & Mobile (`ara_desktop`)

> This file is synchronized with `AGENTS.md`. Always read `AGENTS.md`, `CONTEXT.md`, and `KNOWLEDGE.md` before making any architectural or code changes in `ara_desktop`.

## Core Operating Directives

1. **Read `AGENTS.md` + `CONTEXT.md` First** and proactively inspect `.agents/rules/` and `.agents/skills/`.
2. **Strict Scope & 100% Visual UI Parity**: Modify ONLY files required by the user's request; NEVER alter top-bar layout (`30px` desktop / `44px` mobile), colors, buttons (`Utilities`, `Refresh`, `Force Kamera`), loading screen (`ARA Assessment`), or overlays unless explicitly requested.
3. **Sync `origin/main` & Branch First**: Fetch `origin/main`, create/switch to a feature/fix branch, merge `main` before editing; commit/push only when explicitly requested.
4. **Mandatory 3-Layer Automated Verification Gate**: Run `powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1` (`fvm flutter analyze` + Unit + Integration + Fast Visual E2E `.mp4`/`.webm` + PNG checkpoints inspected via `read_file`) after every change.
5. **Change Impact Reasoning + Self-Improvement Loop**: Audit `git diff` line-by-line, include `### Audit Dampak & Side-Effect (Change Impact Reasoning)`, append `BEFORE`/`AFTER` to `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`, update affected skills/docs + `secondbrain`, and provide numbered **Manual Testing Handover** steps.
