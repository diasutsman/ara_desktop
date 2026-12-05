---
trigger: always_on
---

# Rule: Mandatory 3-Layer Automated Testing & Flutter Visual E2E Video Recording

Every feature, optimization, or bugfix in `ara_desktop` MUST be verified across all 3 automated layers before completion:

1. **Static Analysis**: `fvm flutter analyze` MUST pass with `0` issues.
2. **Layer 1 — Unit Tests (`test/`)**: Pure policy evaluators, URL/route detection, SEB plist parsing, retry backoff/jitter math, watchdog cache invalidation, and file-logger guards.
3. **Layer 2 — Integration Tests (`test/`)**: Service orchestration, MethodChannel/lifecycle coordination, Office document/launcher contracts, and `WebViewScreen` controller/notifier behavior.
4. **Layer 3 — Automated Visual Flutter E2E + Dual Video (`.mp4` + `.webm`) + Multimodal PNG Vision QA (`test/e2e/`)**:
   - Execute silently in headless `visual` mode (`scripts/testing/run_flutter_e2e_video.ps1 -Mode visual`) using `test/helpers/ara_visual_e2e_recorder.dart` (loading real TTF/OTF fonts via `dart:ui.loadFontFromList` so zero `Ahem` placeholder boxes appear) so no OS windows hijack developer focus.
   - Produce BOTH universally playable **H.264 `.mp4`** (`libx264`, `yuv420p`, `+faststart`) and **`.webm`** under `e2e_videos/`, verified via `ffprobe`.
   - Open EVERY captured checkpoint PNG via `read_file` to visually verify 100% UI parity and zero layout/overflow/contrast defects.
5. **Unified Gate Command**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1
   ```
   Never claim work is fixed or complete without fresh passing output and visual PNG inspection.
