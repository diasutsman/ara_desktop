---
name: ara-flutter-e2e-video
description: Fast, headless, zero-popup Flutter Visual E2E testing with real TTF/OTF font rendering, H.264 .mp4 + .webm video encoding, and mandatory multimodal Vision QA on PNG checkpoints for ara_desktop.
---

# ARA Flutter Automated E2E Video & Vision QA Playbook

Use this skill after any UI, WebView screen, overlay, kiosk badge, dialog, or workflow change in `ara_desktop` to produce deterministic, non-intrusive visual E2E proof.

---

## 1. Headless-First Rule (Never Steal Desktop Focus)

- Default mode is **`-Mode visual`** (~10–25 seconds, zero C++ rebuild, zero GUI window popup).
- Never launch a visible foreground Windows window during routine verification unless the user explicitly asks to watch a live native `-Mode windows-integration` recording.

---

## 2. Unified Commands

### Full 3-Layer Gate (Analyze + Unit + Integration + Visual E2E Video)
```powershell
powershell -ExecutionPolicy Bypass -File scripts/testing/run_all_tests.ps1
```

### Fast Visual E2E Video Only (~10–20s)
```powershell
powershell -ExecutionPolicy Bypass -File scripts/testing/run_flutter_e2e_video.ps1 -Mode visual -TestFile test/e2e/ara_ui_parity_visual_e2e_test.dart
```

### Optional Real Native Windows Integration Recording (Only When Requested)
```powershell
powershell -ExecutionPolicy Bypass -File scripts/testing/run_flutter_e2e_video.ps1 -Mode windows-integration -TestFile integration_test/<file>.dart
```

---

## 3. Architecture of `AraVisualE2eRecorder`

Located in `test/helpers/ara_visual_e2e_recorder.dart` and paired with `scripts/testing/flutter_video_recorder.py`:

1. **Zero-Overhead Unit Mode**: Reads `--dart-define=E2E_FRAMES_DIR=<path>`. When empty (normal `fvm flutter test`), frame capture is a complete no-op.
2. **Real Font Loading (No Ahem Squares)**: `AraVisualE2eRecorder.loadRealFonts()` loads Windows system sans fonts (`Segoe UI` / `Arial`) and Flutter's `materialicons-regular.otf` via `dart:ui.loadFontFromList(...)` into `AraVisualSans`, `Roboto`, `FlutterTest`, `Segoe UI`, and `MaterialIcons` so every text label and icon renders crisply in `RepaintBoundary.toImage()`.
3. **QA HUD & Robot (`AraVisualQaShell` + `AraVisualE2eRobot`)**:
   - Step header banner showing the active scenario step.
   - Animated amber/red cursor dot gliding to real widget centers (`glideAndTap`).
   - Green verification proof bar at the end of the scenario (`finishWithProof`).
4. **Dual Video + Checkpoint Pipeline**:
   - `scripts/testing/flutter_video_recorder.py encode-frames` encodes universally playable H.264 `.mp4` (`libx264`, `yuv420p`, `-movflags +faststart`) + `.webm` (VP8/VP9), preserves `*_checkpoints/*.png`, and verifies `codec == "h264"` and `duration_s > 0` via `ffprobe`.

---

## 4. Mandatory Multimodal Vision QA

Passing Dart assertions alone is NOT sufficient for visual proof:
1. After `run_flutter_e2e_video.ps1` / `run_all_tests.ps1` finishes, inspect EVERY PNG inside `e2e_videos/<timestamp>_<scenario>/<scenario>_checkpoints/` via `read_file`.
2. Explicitly verify:
   - Zero `Ahem` solid rectangle boxes (crisp typography & Material icons).
   - Zero clipped/overflowed yellow-black stripes (`RenderFlex overflow`).
   - 100% UI parity on the `30px` dark desktop top bar (`Utilities`, `Refresh`, `Force Kamera`, `MODE UJIAN AKTIF`), loading overlay, error overlay, violation banner, and Supervisor Dialog.
3. If any visual glitch appears, fix the root cause and re-run until every PNG is clean.
