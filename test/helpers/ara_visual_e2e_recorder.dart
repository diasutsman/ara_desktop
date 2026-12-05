import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reads the target directory for captured visual QA frames from
/// `--dart-define=E2E_FRAMES_DIR=<path>`.
/// When empty (default normal `fvm flutter test` runs), [AraVisualE2eRecorder]
/// is a zero-overhead no-op so unit and widget suites stay maximally fast.
const String kAraE2eFramesDir = String.fromEnvironment('E2E_FRAMES_DIR');

/// Shared reactive HUD state for [AraVisualQaShell], giving recorded Flutter
/// E2E videos a clear step banner, live animated pointer dot (amber hover /
/// red tap press), and a green verification proof bar at the bottom.
class AraVisualQaState {
  AraVisualQaState({
    String initialTitle = 'ARA Assessment Visual QA — Initializing...',
    String initialDetail = 'Preparing headless UI parity and performance surface',
  })  : stepTitle = ValueNotifier<String>(initialTitle),
        stepDetail = ValueNotifier<String>(initialDetail);

  final ValueNotifier<String> stepTitle;
  final ValueNotifier<String> stepDetail;
  final ValueNotifier<Color> bannerColor = ValueNotifier<Color>(
    const Color(0xFF1E3A8A),
  );
  final ValueNotifier<Offset?> pointerPosition = ValueNotifier<Offset?>(null);
  final ValueNotifier<bool> pointerPressed = ValueNotifier<bool>(false);
  final ValueNotifier<String?> proofSummary = ValueNotifier<String?>(null);

  void dispose() {
    stepTitle.dispose();
    stepDetail.dispose();
    bannerColor.dispose();
    pointerPosition.dispose();
    pointerPressed.dispose();
    proofSummary.dispose();
  }
}

/// Captures crisp `RepaintBoundary` PNG frames and named checkpoints into
/// [outputDir] plus a `manifest.json` consumed by
/// `scripts/testing/flutter_video_recorder.py` to produce universally playable
/// H.264 `.mp4` and `.webm` videos.
class AraVisualE2eRecorder {
  AraVisualE2eRecorder({
    required this.repaintKey,
    String? outputDir,
    this.fps = 12,
    this.pixelRatio = 1.0,
  }) : outputDir = (outputDir ?? kAraE2eFramesDir).trim();

  final GlobalKey repaintKey;
  final String outputDir;
  final int fps;
  final double pixelRatio;

  final List<Map<String, dynamic>> _manifest = <Map<String, dynamic>>[];
  int _frameIndex = 0;
  int _checkpointIndex = 0;

  bool get enabled => outputDir.isNotEmpty;

  /// Loads real system TTF/OTF fonts (`Segoe UI` / `Arial` / `SF` / `DejaVu`
  /// plus Flutter's `materialicons-regular.otf`) directly into Skia via
  /// `dart:ui.loadFontFromList` so headless `RepaintBoundary` E2E videos and
  /// checkpoint PNGs render crisp human-readable typography & Material icons
  /// instead of `flutter_test`'s square `Ahem` placeholder boxes.
  static Future<void> loadRealFonts() async {
    Future<void> loadIntoFamilies(
      List<String> families,
      List<List<String>> candidates,
    ) async {
      final loadedBytes = <Uint8List>[];
      for (final group in candidates) {
        for (final candidate in group) {
          final file = File(candidate);
          if (file.existsSync()) {
            loadedBytes.add(await file.readAsBytes());
            break;
          }
        }
      }
      if (loadedBytes.isEmpty) return;
      for (final family in families) {
        for (final bytes in loadedBytes) {
          await ui.loadFontFromList(bytes, fontFamily: family);
        }
      }
    }

    final winFontsDir = Platform.isWindows
        ? '${Platform.environment['WINDIR'] ?? r'C:\Windows'}\\Fonts'
        : '';

    await loadIntoFamilies(
      const [
        'AraVisualSans',
        'Roboto',
        'FlutterTest',
        'Segoe UI',
        '.SF UI Text',
        'sans-serif',
      ],
      [
        [
          if (winFontsDir.isNotEmpty) '$winFontsDir\\segoeui.ttf',
          if (winFontsDir.isNotEmpty) '$winFontsDir\\arial.ttf',
          '/System/Library/Fonts/Supplemental/Arial.ttf',
          '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
        ],
        [
          if (winFontsDir.isNotEmpty) '$winFontsDir\\seguisb.ttf',
          if (winFontsDir.isNotEmpty) '$winFontsDir\\segoeuib.ttf',
          if (winFontsDir.isNotEmpty) '$winFontsDir\\arialbd.ttf',
          '/System/Library/Fonts/Supplemental/Arial Bold.ttf',
          '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
        ],
      ],
    );

    final materialIconCandidates = <String>[
      '.fvm/flutter_sdk/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    ];
    final flutterRoot = Platform.environment['FLUTTER_ROOT'];
    if (flutterRoot != null && flutterRoot.isNotEmpty) {
      materialIconCandidates.add(
        '$flutterRoot${Platform.pathSeparator}bin${Platform.pathSeparator}cache'
        '${Platform.pathSeparator}artifacts${Platform.pathSeparator}material_fonts'
        '${Platform.pathSeparator}materialicons-regular.otf',
      );
    }
    // Walk up from flutter_tester / dart executable inside Flutter SDK cache
    Directory? cursor = File(Platform.resolvedExecutable).parent;
    for (int i = 0; i < 8 && cursor != null; i++) {
      final candidate = File(
        '${cursor.path}${Platform.pathSeparator}artifacts${Platform.pathSeparator}material_fonts${Platform.pathSeparator}materialicons-regular.otf',
      );
      if (candidate.existsSync()) {
        materialIconCandidates.insert(0, candidate.path);
        break;
      }
      final parent = cursor.parent;
      if (parent.path == cursor.path) break;
      cursor = parent;
    }

    await loadIntoFamilies(
      const ['MaterialIcons'],
      [materialIconCandidates],
    );
  }

  Future<void> init() async {
    if (!enabled) return;
    final dir = Directory(outputDir);
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        await entity.delete(recursive: true);
      }
    } else {
      await dir.create(recursive: true);
    }
    await Directory(
      '$outputDir${Platform.pathSeparator}checkpoints',
    ).create(recursive: true);
  }

  Future<void> capture(
    WidgetTester tester, {
    int holdFrames = 2,
    String? label,
    String? checkpointName,
  }) async {
    if (!enabled) return;
    await tester.pump();
    final boundary =
        repaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return;

    final bytes = await tester.runAsync<List<int>?>(() async {
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        return byteData?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    });
    if (bytes == null || bytes.isEmpty) return;

    _frameIndex++;
    final fileName = 'frame_${_frameIndex.toString().padLeft(4, '0')}.png';
    final file = File('$outputDir${Platform.pathSeparator}$fileName');
    await tester.runAsync(() async {
      await file.writeAsBytes(bytes, flush: true);
      if (checkpointName != null && checkpointName.trim().isNotEmpty) {
        _checkpointIndex++;
        final sanitized = checkpointName.trim().toLowerCase().replaceAll(
          RegExp(r'[^a-z0-9_-]+'),
          '_',
        );
        final hasNumericPrefix = RegExp(r'^\d+_').hasMatch(sanitized);
        final cpBase = hasNumericPrefix
            ? sanitized
            : '${_checkpointIndex.toString().padLeft(2, '0')}_$sanitized';
        final cpFile = File(
          '$outputDir${Platform.pathSeparator}checkpoints'
          '${Platform.pathSeparator}$cpBase.png',
        );
        await cpFile.writeAsBytes(bytes, flush: true);
      }
    });

    _manifest.add({
      'file': fileName,
      'hold_frames': holdFrames,
      if (label != null) 'label': label,
      if (checkpointName != null) 'checkpoint': checkpointName,
    });
  }

  Future<void> flushManifest([WidgetTester? tester]) async {
    if (!enabled) return;
    final manifestFile = File(
      '$outputDir${Platform.pathSeparator}manifest.json',
    );
    Future<void> write() => manifestFile.writeAsString(
      const JsonEncoder.withIndent(
        '  ',
      ).convert({'fps': fps, 'frames': _manifest}),
      flush: true,
    );
    if (tester != null) {
      await tester.runAsync(write);
    } else {
      await write();
    }
  }
}

/// Wraps any Flutter app widget inside a `RepaintBoundary` + QA HUD banner,
/// animated click cursor dot, and green bottom verification proof bar.
class AraVisualQaShell extends StatelessWidget {
  const AraVisualQaShell({
    super.key,
    required this.repaintKey,
    required this.qaState,
    required this.child,
  });

  final GlobalKey repaintKey;
  final AraVisualQaState qaState;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: repaintKey,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  ValueListenableBuilder<Color>(
                    valueListenable: qaState.bannerColor,
                    builder: (context, color, _) {
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
                        ),
                        color: color,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ValueListenableBuilder<String>(
                              valueListenable: qaState.stepTitle,
                              builder: (context, title, _) => Text(
                                title,
                                style: const TextStyle(
                                  fontFamily: 'AraVisualSans',
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  decoration: TextDecoration.none,
                                ),
                              ),
                            ),
                            const SizedBox(height: 2),
                            ValueListenableBuilder<String>(
                              valueListenable: qaState.stepDetail,
                              builder: (context, detail, _) => Text(
                                detail,
                                style: const TextStyle(
                                  fontFamily: 'AraVisualSans',
                                  color: Color(0xFFE0E7FF),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  decoration: TextDecoration.none,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  Expanded(child: child),
                  ValueListenableBuilder<String?>(
                    valueListenable: qaState.proofSummary,
                    builder: (context, proof, _) {
                      if (proof == null || proof.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
                        ),
                        color: const Color(0xFF064E3B),
                        child: Text(
                          proof,
                          style: const TextStyle(
                            fontFamily: 'AraVisualSans',
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<Offset?>(
              valueListenable: qaState.pointerPosition,
              builder: (context, pos, _) {
                if (pos == null) return const SizedBox.shrink();
                return ValueListenableBuilder<bool>(
                  valueListenable: qaState.pointerPressed,
                  builder: (context, pressed, _) {
                    return Positioned(
                      left: pos.dx - 16,
                      top: pos.dy - 16,
                      child: IgnorePointer(
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: (pressed
                                    ? const Color(0xFFEF4444)
                                    : const Color(0xFFF59E0B))
                                .withValues(alpha: 0.34),
                            border: Border.all(
                              color: pressed
                                  ? const Color(0xFFDC2626)
                                  : const Color(0xFFD97706),
                              width: 2.5,
                            ),
                          ),
                          child: Center(
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(0xFFB91C1C),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Playwright-style high-level QA robot that simulates real human cursor moves,
/// taps, and visual checkpoints while recording frames for H.264 MP4 + WebM video.
class AraVisualE2eRobot {
  AraVisualE2eRobot({
    required this.tester,
    required this.qaState,
    required this.recorder,
  });

  final WidgetTester tester;
  final AraVisualQaState qaState;
  final AraVisualE2eRecorder recorder;

  Future<void> setStep(
    String title,
    String detail, {
    Color color = const Color(0xFF1E3A8A),
    int holdFrames = 6,
    String? checkpointName,
  }) async {
    qaState.stepTitle.value = title;
    qaState.stepDetail.value = detail;
    qaState.bannerColor.value = color;
    await tester.pump();
    await recorder.capture(
      tester,
      holdFrames: holdFrames,
      label: title,
      checkpointName: checkpointName,
    );
  }

  Future<void> glidePointerTo(Offset target, {int steps = 4}) async {
    final start =
        qaState.pointerPosition.value ?? Offset(target.dx, target.dy - 60);
    if (!recorder.enabled) {
      qaState.pointerPosition.value = target;
      return;
    }
    for (int i = 1; i <= steps; i++) {
      final t = i / steps;
      qaState.pointerPosition.value = Offset.lerp(start, target, t);
      await tester.pump();
      await recorder.capture(tester, holdFrames: 1);
    }
  }

  Future<void> glideAndTap(
    Finder finder, {
    String? label,
    String? checkpointName,
    bool settle = false,
  }) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    final center = tester.getCenter(finder);
    await glidePointerTo(center);
    qaState.pointerPressed.value = true;
    await recorder.capture(tester, holdFrames: 2, label: label);
    await tester.tap(finder);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 120));
    }
    qaState.pointerPressed.value = false;
    await recorder.capture(
      tester,
      holdFrames: 4,
      label: label,
      checkpointName: checkpointName,
    );
  }

  Future<void> finishWithProof(
    String title,
    String detail,
    String proofSummary, {
    String checkpointName = 'final_proof',
  }) async {
    qaState.stepTitle.value = title;
    qaState.stepDetail.value = detail;
    qaState.bannerColor.value = const Color(0xFF047857);
    qaState.proofSummary.value = proofSummary;
    qaState.pointerPosition.value = null;
    await tester.pump();
    await recorder.capture(
      tester,
      holdFrames: 16,
      label: title,
      checkpointName: checkpointName,
    );
    await recorder.flushManifest(tester);
  }
}
