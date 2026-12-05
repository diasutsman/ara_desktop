---
trigger: always_on
---

# Rule: Mandatory Step-by-Step Manual Testing Handover

Even when all 3 automated verification layers (`fvm flutter analyze` + Unit + Integration + Visual E2E `.mp4`/`.webm` + PNG Vision QA) pass 100%:

1. **NEVER** auto-merge to `main` or build/publish a production release without explicit user confirmation after manual testing (unless the user explicitly requested a release build).
2. **ALWAYS** remind the user clearly to perform manual smoke verification on the target OS (Windows / macOS / Android / iOS) before releasing.
3. **ALWAYS** provide numbered, concrete step-by-step manual testing instructions:
   - Exact command to launch (`fvm flutter run -d windows` or installed `.exe`).
   - Exact scenarios to exercise (normal login, exam route entry, Office launch via `Utilities`, `Force Kamera`, unauthorized app switch detection, `seb://`/`.seb` link handoff, Task Manager CPU/RAM observation).
   - Exact expected observable outcomes.
