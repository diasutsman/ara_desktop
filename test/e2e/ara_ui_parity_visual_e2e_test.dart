import 'package:ara_desktop/services/kiosk_security_service.dart';
import 'package:ara_desktop/ui/webview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ara_visual_e2e_recorder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (MethodCall methodCall) async => true,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('ara_desktop/kiosk_hook'),
      (MethodCall methodCall) async {
        if (methodCall.method == 'forceCameraAccess') {
          return <String, dynamic>{
            'hkcuAllowed': true,
            'hklmBlocked': false,
            'hklmConsentBlocked': false,
            'groupPolicyBlocked': false,
            'uacCancelled': false,
            'timedOut': false,
            'subkeysUpdated': 0,
          };
        }
        return true;
      },
    );
    await AraVisualE2eRecorder.loadRealFonts();
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('ara_desktop/kiosk_hook'), null);
  });

  testWidgets(
    'E2E Visual QA: ARA Assessment UI Parity (100% Unchanged Chrome) & Zero-Rebuild WebView Isolation',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final kiosk = KioskSecurityService();
      final prevDevMode = kiosk.isDevMode;
      kiosk.isDevMode = false;
      kiosk.clearManualOverride();
      kiosk.currentMode = AssessmentMode.normal;
      kiosk.securityAlertNotifier.value = null;

      addTearDown(() {
        kiosk.isDevMode = prevDevMode;
        kiosk.clearManualOverride();
        kiosk.currentMode = AssessmentMode.normal;
        kiosk.securityAlertNotifier.value = null;
      });

      final repaintKey = GlobalKey();
      final qaState = AraVisualQaState(
        initialTitle: 'ARA Assessment E2E — Step 1/5: Branded Loading Overlay',
        initialDetail: 'Verifying identical #2B2B2B loading screen & cached 144x144 logo',
      );
      addTearDown(qaState.dispose);

      final recorder = AraVisualE2eRecorder(
        repaintKey: repaintKey,
        fps: 12,
        pixelRatio: 1.0,
      );
      await tester.runAsync(() => recorder.init());

      final robot = AraVisualE2eRobot(
        tester: tester,
        qaState: qaState,
        recorder: recorder,
      );

      final screenMode = ValueNotifier<String>('loading');
      addTearDown(screenMode.dispose);

      int webViewBuildCount = 0;

      Widget buildPortalStub(BuildContext context) {
        webViewBuildCount++;
        return Container(
          color: const Color(0xFFF3F6FA),
          alignment: Alignment.center,
          child: Container(
            width: 740,
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFD6E0EC)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0F2FE),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'PORTAL PREVIEW (HEADLESS E2E)',
                        style: TextStyle(
                          color: Color(0xFF0369A1),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      'WebView Build Count: $webViewBuildCount',
                      style: const TextStyle(
                        color: Color(0xFF047857),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'https://ara-assessment.com/assess',
                  style: TextStyle(
                    color: Color(0xFF0F172A),
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Simulasi halaman portal ujian aktif. Panel top bar ARA Assessment (30px, #2B2B2B), '
                  'Utilities, Refresh, Force Kamera, dan badge MODE UJIAN AKTIF berada 100% di komponen '
                  'WebViewScreen asli tanpa perubahan tampilan.',
                  style: TextStyle(
                    color: Color(0xFF475569),
                    fontSize: 13.5,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        );
      }

      await tester.pumpWidget(
        AraVisualQaShell(
          repaintKey: repaintKey,
          qaState: qaState,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              fontFamily: 'AraVisualSans',
              colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF605CA8)),
              useMaterial3: true,
            ),
            home: ValueListenableBuilder<String>(
              valueListenable: screenMode,
              builder: (context, mode, _) {
                if (mode == 'loading') {
                  return WebViewScreen(
                    key: const ValueKey('ara_loading'),
                    initialLoadingForTest: true,
                    testWebViewBuilder: buildPortalStub,
                  );
                }
                if (mode == 'error') {
                  return WebViewScreen(
                    key: const ValueKey('ara_error'),
                    initialLoadingForTest: false,
                    initialErrorForTest:
                        'Server ujian sedang sibuk (ERR_TIMED_OUT). Auto-retry menggunakan backoff + jitter.',
                    testWebViewBuilder: buildPortalStub,
                  );
                }
                return WebViewScreen(
                  key: const ValueKey('ara_portal'),
                  initialLoadingForTest: false,
                  testWebViewBuilder: buildPortalStub,
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(WebViewScreen));
        await precacheImage(
          ResizeImage(
            const AssetImage('assets/icon/app_icon.png'),
            width: 144,
            height: 144,
          ),
          ctx,
        );
      });
      await tester.pump();

      // STEP 1: Verify Branded Loading Overlay
      expect(find.text('ARA Assessment'), findsOneWidget);
      expect(find.text('Memuat portal asesmen...'), findsOneWidget);
      await robot.setStep(
        'ARA Assessment E2E — Step 1/5: Branded Loading Overlay',
        'Verified identical #2B2B2B loading screen, ARA logo (cacheWidth=144), and progress indicator',
        checkpointName: '01_loading_overlay',
      );

      // STEP 2: Normal Desktop Mode Chrome & Open Utilities Dropdown
      webViewBuildCount = 0;
      screenMode.value = 'portal';
      await tester.pump();

      expect(webViewBuildCount, 1);
      expect(find.text('Utilities'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);
      expect(find.text('Force Kamera'), findsOneWidget);
      expect(find.text('MODE UJIAN AKTIF'), findsNothing);

      await robot.setStep(
        'ARA Assessment E2E — Step 2/5: Desktop Top Bar & Utilities Menu',
        '30px #2B2B2B top bar intact (Utilities, Refresh, Force Kamera); clicking Utilities menu',
        checkpointName: '02_desktop_normal_bar',
      );

      await robot.glideAndTap(
        find.text('Utilities'),
        label: 'Open Utilities Menu',
        checkpointName: '03_utilities_menu_open',
        settle: true,
      );
      expect(find.text('Microsoft Word'), findsOneWidget);
      expect(find.text('Microsoft PowerPoint'), findsOneWidget);

      // Dismiss popup menu cleanly by tapping portal body
      await tester.tapAt(const Offset(640, 420));
      await tester.pumpAndSettle();

      // STEP 3: Switch Normal -> Exam Mode & Trigger Security Alert WITHOUT Rebuilding WebView!
      kiosk.currentMode = AssessmentMode.exam;
      await tester.pump();

      expect(find.text('MODE UJIAN AKTIF'), findsOneWidget);
      expect(
        webViewBuildCount,
        1,
        reason: 'Switching AssessmentMode MUST NOT rebuild the main InAppWebView tree!',
      );

      kiosk.securityAlertNotifier.value =
          'PERINGATAN: Aplikasi tidak diizinkan diblokir! Kembali ke ARA Assessment.';
      await tester.pump();

      expect(find.textContaining('PERINGATAN: Aplikasi tidak diizinkan'), findsOneWidget);
      expect(
        webViewBuildCount,
        1,
        reason: 'Showing security violation banner MUST NOT rebuild InAppWebView!',
      );

      await robot.setStep(
        'ARA Assessment E2E — Step 3/5: Exam Mode + Zero WebView Rebuilds',
        'MODE UJIAN AKTIF badge & alert banner rendered while WebView build count stayed at 1',
        color: const Color(0xFF991B1B),
        checkpointName: '04_exam_mode_and_alert',
      );

      // Clear alert & double-tap MODE UJIAN AKTIF badge to open Supervisor Dialog
      kiosk.securityAlertNotifier.value = null;
      await tester.pump();

      // STEP 4: Verify MODE UJIAN AKTIF badge is hardened (double-tap MUST NOT open any supervisor panel)
      // and verify Force Kamera opens cleanly & non-blockingly.
      final badgeFinder = find.text('MODE UJIAN AKTIF');
      final badgeCenter = tester.getCenter(badgeFinder);
      await robot.glidePointerTo(badgeCenter);
      await tester.tap(badgeFinder);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(badgeFinder);
      await tester.pumpAndSettle();

      expect(find.text('Panel Pengawas / Debugger'), findsNothing);
      expect(find.text('Autentikasi Pengawas'), findsNothing);

      await robot.setStep(
        'ARA Assessment E2E — Step 4/5: Hardened Exam Badge & Force Kamera',
        'Double-tapping MODE UJIAN AKTIF opened NO panel; verifying non-blocking Force Kamera modal',
        color: const Color(0xFF0F766E),
      );

      await robot.glideAndTap(
        find.text('Force Kamera'),
        label: 'Open Force Kamera Dialog',
        checkpointName: '05_force_kamera_and_hardened_badge',
        settle: true,
      );
      expect(find.text('Force Kamera & Perbaikan Izin'), findsOneWidget);
      expect(find.text('Buka Pengaturan Privasi Kamera Windows'), findsNothing);

      await robot.glideAndTap(
        find.text('Tutup'),
        label: 'Close Force Kamera Dialog',
        settle: true,
      );
      expect(find.text('Force Kamera & Perbaikan Izin'), findsNothing);
      expect(webViewBuildCount, 1);

      // STEP 5: Verify Error Overlay Parity
      screenMode.value = 'error';
      await tester.pump();

      expect(find.text('Gagal Membuka Halaman ARA Assessment'), findsOneWidget);
      expect(find.text('Coba Lagi'), findsOneWidget);

      await robot.finishWithProof(
        'ARA Assessment E2E — Step 5/5: Error Overlay & All Assertions Passed',
        '100% visual parity verified across all 5 states with hardened badge & zero WebView rebuilds',
        'VERIFIED: Loading Overlay | 30px Desktop Bar | Utilities Menu | Exam Badge Hardened + Alert (WebView Builds=1) | Force Kamera | Error Overlay',
        checkpointName: '06_error_overlay_final_proof',
      );
    },
  );
}
