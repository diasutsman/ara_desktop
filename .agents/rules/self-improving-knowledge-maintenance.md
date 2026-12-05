---
trigger: always_on
---

# Mandatory Continuous Self-Improving Knowledge Maintenance Rule

Treat `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, `CONTEXT.md`, `KNOWLEDGE.md`, `.agents/rules/`, and `.agents/skills/` as a living system that evolves automatically with every meaningful change in `ara_desktop`:

1. Execute `.agents/skills/self-improving-skill-loop/SKILL.md` (`OBSERVE -> INSPECT -> AMEND -> EVALUATE`) before completing any feature, optimization, or bugfix.
2. Append a structured `BEFORE` / Root Cause / `AFTER` / Modified Files / Verification entry to `.agents/skills/ara-desktop-repo-knowledge/references/chronological-bugfix-and-commit-ledger.md`.
3. Update the owning skill in `.agents/skills/<skill>/SKILL.md` (and `CONTEXT.md` / `KNOWLEDGE.md` / `AGENTS.md` when critical invariants change).
4. Add protective inline comments (`// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/<skill>/SKILL.md): ...`) on critical fixed invariants without changing runtime behavior.
5. Persist a concise, secret-free summary into `secondbrain` (`create_memory`).
