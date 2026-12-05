---
name: self-improving-skill-loop
description: Closed-loop OBSERVE -> INSPECT -> AMEND -> EVALUATE self-improvement protocol for maintaining ara_desktop .agents/ skills, rules, CONTEXT.md, KNOWLEDGE.md, and Second Brain memory after every meaningful task.
---

# Self-Improving Agent Knowledge Loop (`ara_desktop`)

Run this 4-step loop after every completed bugfix, optimization, release change, or user correction in `ara_desktop`.

---

## Step 1: OBSERVE
Capture concrete evidence from the completed task:
- Root cause of the bug or performance bottleneck (exact file, symbol, and platform behavior).
- Any surprising constraint (e.g., Windows Optimus blank screen, non-AVX2 Celeron crash, macOS `isForMainFrame == null`, Android `FLAG_SECURE`, iOS AAC).
- Any repeated user preference or workflow correction.

## Step 2: INSPECT
Check existing knowledge files before adding duplicate notes:
- `CONTEXT.md` and `KNOWLEDGE.md`
- `.agents/rules/*.md`
- `.agents/skills/*/SKILL.md`
- `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`
- `secondbrain` MCP (`project_context` for `ara_desktop`)

## Step 3: AMEND
Apply minimal, high-signal, non-duplicated updates:
1. **Inline Code Guard**: Add a concise `// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/<skill>/SKILL.md):` comment above subtle non-obvious fixes so future edits do not silently regress them.
2. **Chronological Ledger**: Append a dated entry (`BEFORE`, `Root Cause`, `AFTER`, `Files`, `Verification`) to `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`.
3. **Domain Skill / Rule Update**: Update the owning `.agents/skills/<name>/SKILL.md` or create a new focused skill if a genuinely new subsystem was introduced.
4. **Root Docs**: Keep `CONTEXT.md` and `KNOWLEDGE.md` synced with active architecture, version, and test commands.
5. **Second Brain**: Save a concise structured memory via `secondbrain` (`create_memory`, project `ara_desktop`) — strictly zero secrets, tokens, or passwords.
6. **Global Generalization**: If the lesson applies universally across stacks (not just `ara_desktop`), also update the global rule/skill under `C:\Users\Dias\.gemini\config\`.

## Step 4: EVALUATE
- Confirm zero contradictory rules between `AGENTS.md`, `.agents/rules/`, and `.agents/skills/`.
- Confirm zero secrets or raw transcripts leaked into Markdown files.
- Confirm automated regression tests pin every documented invariant so CI/local gates fail immediately if a future edit breaks the rule.
