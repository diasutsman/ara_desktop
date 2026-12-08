import 'package:ara_desktop/config/env_config.dart';
import 'package:ara_desktop/services/assessment_detector.dart';
import 'package:ara_desktop/services/kiosk_security_service.dart';
import 'package:ara_desktop/services/office_document_service.dart';
import 'package:ara_desktop/services/supervisor_auth_service.dart';
import 'package:ara_desktop/ui/webview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
          'hklmBlocked': true,
          'hklmConsentBlocked': false,
          'groupPolicyBlocked': true,
          'uacCancelled': false,
          'timedOut': false,
          'subkeysUpdated': 0,
        };
      }
      return true;
    },
  );

  group('Finding 1 — SupervisorAuthService SHA-256 PIN Gate & Lockout', () {
    late SupervisorAuthService auth;

    setUp(() {
      auth = SupervisorAuthService();
      auth.resetState();
      EnvConfig.releaseModeOverrideForTest = true;
      SupervisorAuthService.pinHashOverrideForTest = '';
      SupervisorAuthService.pinSaltOverrideForTest = 'ara-supervisor-v1';
    });

    tearDown(() {
      auth.resetState();
      EnvConfig.releaseModeOverrideForTest = null;
      SupervisorAuthService.pinHashOverrideForTest = null;
      SupervisorAuthService.pinSaltOverrideForTest = null;
    });

    test('pure Dart SHA-256 matches official NIST test vectors', () {
      expect(
        SupervisorAuthService.sha256Hex(''),
        equals('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'),
      );
      expect(
        SupervisorAuthService.sha256Hex('abc'),
        equals('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'),
      );
      expect(
        SupervisorAuthService.sha256Hex('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        equals('248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1'),
      );
    });

    test('supervisor panel is completely disabled in release when no compile-time PIN hash exists', () {
      expect(auth.isReleasePinConfigured, isFalse);
      expect(auth.isSupervisorPanelEnabled, isFalse);
      expect(auth.requiresPin, isTrue);

      final res = auth.verifyPin('123456');
      expect(res.status, equals(SupervisorPinVerificationStatus.notConfigured));
      expect(res.isVerified, isFalse);
    });

    test('verifies salted PBKDF2-HMAC-SHA256 PIN and enforces monotonic exponential lockout after 5 failures', () {
      // Verify default production helper generates 100,000-iteration PBKDF2 format
      final prodHash = SupervisorAuthService.computeSaltedPinHash('847291');
      expect(prodHash, startsWith('pbkdf2_sha256\$100000\$'));

      // Use 2000 iterations in lockout-loop test for snappy test execution
      final hash = SupervisorAuthService.computeSaltedPinHash('847291', iterations: 2000);
      SupervisorAuthService.pinHashOverrideForTest = hash;

      var fakeMonotonicMs = 10000;
      auth.monotonicMsProvider = () => fakeMonotonicMs;

      expect(auth.isReleasePinConfigured, isTrue);
      expect(auth.isSupervisorPanelEnabled, isTrue);

      // 4 invalid attempts decrement remaining attempts cleanly
      for (var i = 1; i <= 4; i++) {
        final bad = auth.verifyPin('00000$i');
        expect(bad.status, equals(SupervisorPinVerificationStatus.invalidPin));
        expect(bad.remainingAttempts, equals(5 - i));
      }

      // 5th invalid attempt engages 60s monotonic lockout
      final locked = auth.verifyPin('999999');
      expect(locked.status, equals(SupervisorPinVerificationStatus.lockedOut));
      expect(locked.lockoutRemaining, equals(const Duration(seconds: 60)));

      // Even the correct PIN is rejected while locked out
      final blockedCorrect = auth.verifyPin('847291');
      expect(blockedCorrect.status, equals(SupervisorPinVerificationStatus.lockedOut));
      expect(blockedCorrect.isVerified, isFalse);

      // After monotonic lockout expires, valid PIN succeeds and resets lockout state
      fakeMonotonicMs += 61000;
      final ok = auth.verifyPin('847291');
      expect(ok.status, equals(SupervisorPinVerificationStatus.verified));
      expect(ok.isVerified, isTrue);
    });

    test('verifyPinAsync offloads high-iteration PBKDF2 to a background Isolate cleanly', () async {
      final hash = SupervisorAuthService.computeSaltedPinHash('739152', iterations: 10000);
      SupervisorAuthService.pinHashOverrideForTest = hash;

      final bad = await auth.verifyPinAsync('000000');
      expect(bad.status, equals(SupervisorPinVerificationStatus.invalidPin));
      expect(bad.remainingAttempts, equals(4));

      final ok = await auth.verifyPinAsync('739152');
      expect(ok.status, equals(SupervisorPinVerificationStatus.verified));
      expect(ok.isVerified, isTrue);
    });
  });

  group('Finding 2 — Release Hardening Blocks .env & Runtime Mutators', () {
    late EnvConfig env;
    late KioskSecurityService kiosk;

    setUp(() {
      env = EnvConfig();
      kiosk = KioskSecurityService();
      EnvConfig.releaseModeOverrideForTest = true;
    });

    tearDown(() {
      EnvConfig.releaseModeOverrideForTest = null;
      kiosk.clearManualOverride();
      kiosk.currentMode = AssessmentMode.normal;
    });

    test('EnvConfig ignores .env and rejects all dev/bypass/local mutations in release mode', () async {
      await env.initialize();

      expect(env.isProduction, isTrue);
      expect(env.isLocal, isFalse);
      expect(env.isDevMode, isFalse);
      expect(env.devBypassLockdown, isFalse);
      expect(env.recordViolationsInDev, isTrue);
      expect(env.currentUrl, equals(EnvConfig.defaultProductionUrl));

      // Attempt every mutator attack vector
      env.targetMode = AppTargetMode.local;
      env.toggleMode();
      env.isDevMode = true;
      env.devBypassLockdown = true;
      env.recordViolationsInDev = false;
      env.customLocalUrl = 'https://evil.example.com';

      expect(env.targetMode, equals(AppTargetMode.production));
      expect(env.isProduction, isTrue);
      expect(env.isLocal, isFalse);
      expect(env.isDevMode, isFalse);
      expect(env.devBypassLockdown, isFalse);
      expect(env.recordViolationsInDev, isTrue);
      expect(env.currentUrl, equals(EnvConfig.defaultProductionUrl));
    });

    test('KioskSecurityService blocks dev mode, bypass toggle, dev whitelist, and manual Normal unlock in release', () async {
      kiosk.isDevMode = true;
      kiosk.devBypassLockdown = true;
      expect(kiosk.isDevMode, isFalse);
      expect(kiosk.devBypassLockdown, isFalse);

      await kiosk.toggleDevBypassLockdown();
      expect(kiosk.devBypassLockdown, isFalse);

      // Dev tools MUST remain blocked even if someone passes isDevBypass: true directly
      final evalTaskMgr = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'taskmgr.exe',
        className: 'TaskManagerWindow',
        windowTitle: 'Task Manager',
        isOwnProcess: false,
        isDevBypass: true,
      );
      expect(evalTaskMgr.isBlocked, isTrue);

      final evalCode = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'code.exe',
        className: 'Chrome_WidgetWin_1',
        windowTitle: 'VS Code',
        isOwnProcess: false,
        isDevBypass: true,
      );
      expect(evalCode.isBlocked, isTrue);

      // Manual unlock to Normal mode MUST be denied in release
      await kiosk.setMode(AssessmentMode.exam);
      await kiosk.setManualMode(AssessmentMode.normal);
      expect(kiosk.currentMode, equals(AssessmentMode.exam));
    });
  });

  group('Finding 4 — UIPI Elevated & Frozen Window Watchdog Backoff', () {
    late KioskSecurityService kiosk;

    setUp(() {
      kiosk = KioskSecurityService();
      kiosk.watchdogNowProvider = DateTime.now;
      kiosk.resetBlockedWindowState();
    });

    tearDown(() {
      kiosk.watchdogNowProvider = DateTime.now;
      kiosk.resetBlockedWindowState();
    });

    test('immediately latches UIPI-elevated window (Server Manager) and emits 30s heartbeat only', () {
      const serverMgrHwnd = 0x55550001;
      const serverMgrPid = 9001;
      var fakeNow = DateTime(2026, 12, 8, 12, 0, 0);
      kiosk.watchdogNowProvider = () => fakeNow;

      expect(
        kiosk.shouldAttemptActiveTakeover(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isTrue,
      );

      // Native Win32 Token Integrity check reports elevated=true without fighting/flickering
      kiosk.recordTakeoverOutcome(
        hwndAddress: serverMgrHwnd,
        pid: serverMgrPid,
        elevated: true,
        foregroundAcquired: false,
      );

      // Subsequent 200ms ticks MUST NOT keep fighting this elevated window
      expect(kiosk.isElevatedWindowLatched(hwndAddress: serverMgrHwnd, pid: serverMgrPid), isTrue);
      expect(
        kiosk.shouldAttemptActiveTakeover(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isFalse,
      );

      // Violation emitted ONCE immediately, suppressed at +10s, allowed again as 30s heartbeat at +31s
      expect(
        kiosk.claimUncontrollableWindowViolation(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isTrue,
      );
      fakeNow = fakeNow.add(const Duration(seconds: 10));
      expect(
        kiosk.claimUncontrollableWindowViolation(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isFalse,
      );
      fakeNow = fakeNow.add(const Duration(seconds: 21));
      expect(
        kiosk.claimUncontrollableWindowViolation(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isTrue,
      );

      // Once user closes/minimizes elevated window and returns to ARA, state resets cleanly
      kiosk.resetBlockedWindowState();
      expect(kiosk.isElevatedWindowLatched(hwndAddress: serverMgrHwnd, pid: serverMgrPid), isFalse);
      expect(
        kiosk.shouldAttemptActiveTakeover(hwndAddress: serverMgrHwnd, pid: serverMgrPid),
        isTrue,
      );
    });

    test('non-elevated window (e.g. Chrome mid-drag) uses bounded 1.5s retry cooldown, NEVER permanent latch', () {
      const chromeHwnd = 0x77770002;
      const chromePid = 7002;
      var fakeNow = DateTime(2026, 12, 8, 12, 0, 0);
      kiosk.watchdogNowProvider = () => fakeNow;

      kiosk.recordTakeoverOutcome(
        hwndAddress: chromeHwnd,
        pid: chromePid,
        elevated: false,
        foregroundAcquired: false,
      );
      expect(kiosk.shouldAttemptActiveTakeover(hwndAddress: chromeHwnd, pid: chromePid), isTrue);

      kiosk.recordTakeoverOutcome(
        hwndAddress: chromeHwnd,
        pid: chromePid,
        elevated: false,
        foregroundAcquired: false,
      );
      expect(kiosk.isElevatedWindowLatched(hwndAddress: chromeHwnd, pid: chromePid), isFalse);
      expect(kiosk.shouldAttemptActiveTakeover(hwndAddress: chromeHwnd, pid: chromePid), isFalse);

      // After 1.6s bounded cooldown expires, watchdog MUST retry against non-elevated Chrome!
      fakeNow = fakeNow.add(const Duration(milliseconds: 1600));
      expect(kiosk.shouldAttemptActiveTakeover(hwndAddress: chromeHwnd, pid: chromePid), isTrue);

      // Different window is always evaluated immediately
      expect(kiosk.shouldAttemptActiveTakeover(hwndAddress: 0x88880003, pid: 8003), isTrue);
    });

    test('blocks Start Menu, Windows Search, standalone WebView2, Task View, and spoofed %TEMP%\\winword.exe', () {
      for (final exe in [
        'searchhost.exe',
        'startmenuexperiencehost.exe',
        'shellexperiencehost.exe',
        'msedgewebview2.exe',
        'consent.exe',
        'pickerhost.exe',
      ]) {
        final eval = kiosk.evaluateWindowPolicy(
          mode: AssessmentMode.exam,
          processExe: exe,
          className: 'Chrome_WidgetWin_1',
          windowTitle: 'Test',
          isOwnProcess: false,
          isDevBypass: false,
        );
        expect(eval.isBlocked, isTrue, reason: '$exe MUST be blocked during exam!');
      }

      // Own portal file upload picker (#32770 owned by ARA process) is allowed
      final ownPicker = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'msedgewebview2.exe',
        className: '#32770',
        windowTitle: 'Open',
        isOwnProcess: false,
        isOwnedByOwnProcess: true,
        isDevBypass: false,
      );
      expect(ownPicker.isAllowed, isTrue);

      // Task View under explorer.exe is blocked
      final taskView = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'explorer.exe',
        className: 'MultitaskingViewFrame',
        windowTitle: 'Task View',
        isOwnProcess: false,
        isDevBypass: false,
      );
      expect(taskView.isBlocked, isTrue);

      // Spoofed Chrome renamed to %TEMP%\winword.exe is BLOCKED
      final spoofedWord = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'winword.exe',
        processFullPath: r'C:\Users\Student\AppData\Local\Temp\winword.exe',
        className: 'Chrome_WidgetWin_1',
        windowTitle: 'Google',
        isOwnProcess: false,
        isDevBypass: false,
      );
      expect(spoofedWord.isBlocked, isTrue);

      // NEW-CRIT-01: Spoofed helper binaries, fake nested Program Files dirs, path traversal,
      // and user-writable WPS Office under %LOCALAPPDATA% MUST ALL BE BLOCKED!
      final spoofedCases = <Map<String, String>>[
        {'exe': 'sdxhelper.exe', 'path': r'C:\Users\Student\AppData\Local\Temp\sdxhelper.exe'},
        {'exe': 'dwm.exe', 'path': r'C:\Users\Student\AppData\Local\Temp\dwm.exe'},
        {'exe': 'ctfmon.exe', 'path': r'C:\Users\Student\Downloads\ctfmon.exe'},
        {'exe': 'winword.exe', 'path': r'C:\Users\Student\Desktop\Program Files\Microsoft Office\winword.exe'},
        {'exe': 'winword.exe', 'path': r'C:\Program Files\Microsoft Office\..\Users\Student\winword.exe'},
        {'exe': 'wps.exe', 'path': r'C:\Users\Student\AppData\Local\Kingsoft\WPS Office\wps.exe'},
      ];
      for (final c in spoofedCases) {
        final eval = kiosk.evaluateWindowPolicy(
          mode: AssessmentMode.exam,
          processExe: c['exe']!,
          processFullPath: c['path']!,
          className: 'Chrome_WidgetWin_1',
          windowTitle: 'Spoofed',
          isOwnProcess: false,
          isDevBypass: false,
        );
        expect(eval.isBlocked, isTrue, reason: '${c['path']} MUST be blocked during exam!');
      }

      // Genuine Microsoft Office & anchored Windows System32 helper paths are ALLOWED
      final realWord = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'winword.exe',
        processFullPath: r'C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE',
        className: 'OpusApp',
        windowTitle: 'Doc1 - Word',
        isOwnProcess: false,
        isDevBypass: false,
      );
      expect(realWord.isAllowed, isTrue);

      final realCtfmon = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'ctfmon.exe',
        processFullPath: r'C:\Windows\System32\ctfmon.exe',
        className: 'CiceroUIWndFrame',
        windowTitle: '',
        isOwnProcess: false,
        isDevBypass: false,
      );
      expect(realCtfmon.isAllowed, isTrue);

      final realC2R = kiosk.evaluateWindowPolicy(
        mode: AssessmentMode.exam,
        processExe: 'sdxhelper.exe',
        processFullPath: r'C:\Program Files\Common Files\Microsoft Shared\ClickToRun\SDXHelper.exe',
        className: 'Static',
        windowTitle: '',
        isOwnProcess: false,
        isDevBypass: false,
      );
      expect(realC2R.isAllowed, isTrue);
    });
  });

  group('Pentest Guards — Portal Domain Allowlist, Route Collisions & JS Bridge Safety', () {
    test('allows only official ara-assessment.com origins in release mode', () {
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'https://ara-assessment.com/assess/ujian/1',
          releaseHardenedOverride: true,
        ),
        isTrue,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'https://cdn.ara-assessment.com/file',
          releaseHardenedOverride: true,
        ),
        isTrue,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'http://localhost/new_ara',
          releaseHardenedOverride: true,
        ),
        isFalse,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'https://ara-assessment.com.evil.com/phish',
          releaseHardenedOverride: true,
        ),
        isFalse,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'file:///C:/Windows/System32/cmd.exe',
          releaseHardenedOverride: true,
        ),
        isFalse,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'http://ara-assessment.com/assess/ujian/1',
          releaseHardenedOverride: true,
        ),
        isFalse,
      );
      expect(
        AssessmentDetector.isAllowedPortalUrl(
          'http://localhost/new_ara',
          releaseHardenedOverride: false,
        ),
        isTrue,
      );
    });

    test('OfficeDocumentService blocks non-portal and plain-HTTP URLs in release mode', () async {
      EnvConfig.releaseModeOverrideForTest = true;
      addTearDown(() => EnvConfig.releaseModeOverrideForTest = null);

      final externalRes = await OfficeDocumentService().downloadAndOpen(
        url: Uri.parse('https://evil.example.com/malicious.docx'),
      );
      expect(externalRes.success, isFalse);

      final httpPortalRes = await OfficeDocumentService().downloadAndOpen(
        url: Uri.parse('http://ara-assessment.com/assess/doc.docx'),
      );
      expect(httpPortalRes.success, isFalse);
    });

    test('exam routes containing /logika, /step-1, or /user-123 stay locked & external URLs cannot unlock exam', () {
      EnvConfig.releaseModeOverrideForTest = true;
      final kiosk = KioskSecurityService();
      final detector = AssessmentDetector();
      addTearDown(() {
        EnvConfig.releaseModeOverrideForTest = null;
        kiosk.currentMode = AssessmentMode.normal;
      });

      expect(AssessmentDetector.isExamRouteUrl('https://ara-assessment.com/assess/exam/logika'), isTrue);
      expect(AssessmentDetector.isExamRouteUrl('https://ara-assessment.com/assess/ujian/step-1'), isTrue);
      expect(AssessmentDetector.isExamRouteUrl('https://ara-assessment.com/assess/soal/user-123'), isTrue);

      detector.evaluateUrl('https://ara-assessment.com/assess/ujian/step-1');
      expect(kiosk.currentMode, equals(AssessmentMode.exam));

      // External non-portal URL MUST NEVER unlock exam mode back to normal!
      detector.evaluateUrl('https://chatgpt.com/');
      expect(kiosk.currentMode, equals(AssessmentMode.exam));
    });

    test('injected JS removes F12 supervisor trigger and neutralizes window.print()', () {
      expect(AssessmentDetector.injectedScript, isNot(contains('onSupervisorPanelTrigger')));
      expect(AssessmentDetector.injectedScript, contains('window.print = function() {}'));
    });
  });

  group('Widget Integration — Release Supervisor & Group-Policy Camera UI', () {
    tearDown(() {
      EnvConfig.releaseModeOverrideForTest = null;
      SupervisorAuthService.pinHashOverrideForTest = null;
      SupervisorAuthService().resetState();
      KioskSecurityService().clearManualOverride();
      KioskSecurityService().currentMode = AssessmentMode.normal;
    });

    testWidgets('double-tapping MODE UJIAN AKTIF & Ctrl+F12/Alt+F12 NEVER open supervisor panel in release',
        (WidgetTester tester) async {
      EnvConfig.releaseModeOverrideForTest = true;
      SupervisorAuthService.pinHashOverrideForTest = '';
      final kiosk = KioskSecurityService();
      kiosk.currentMode = AssessmentMode.exam;

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: WebViewScreen(
            initialLoadingForTest: false,
            testWebViewBuilder: (_) => const ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pump();

      // Badge exists, tooltip does NOT invite participants to double-click for supervisor panel
      final badge = find.text('MODE UJIAN AKTIF');
      expect(badge, findsOneWidget);
      final tooltip = tester.widget<Tooltip>(find.ancestor(of: badge, matching: find.byType(Tooltip)));
      expect(tooltip.message, isNot(contains('Double-click')));
      expect(tooltip.message, isNot(contains('panel pengawas')));

      // Double-tap badge -> no dialog
      await tester.tap(badge);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(badge);
      await tester.pumpAndSettle();
      expect(find.text('Panel Pengawas / Debugger'), findsNothing);
      expect(find.text('Autentikasi Pengawas'), findsNothing);

      // Ctrl+F12 -> no dialog
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Panel Pengawas / Debugger'), findsNothing);
      expect(find.text('Autentikasi Pengawas'), findsNothing);

      // Alt+F12 -> no dialog
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(find.text('Panel Pengawas / Debugger'), findsNothing);
      expect(find.text('Autentikasi Pengawas'), findsNothing);
    });

    testWidgets('provisioned Release PIN gate rejects wrong PIN and hides all dev/bypass/unlock options on valid PIN',
        (WidgetTester tester) async {
      EnvConfig.releaseModeOverrideForTest = true;
      SupervisorAuthService.pinHashOverrideForTest =
          SupervisorAuthService.computeSaltedPinHash('654321', iterations: 2000);
      final kiosk = KioskSecurityService();
      kiosk.currentMode = AssessmentMode.exam;

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: WebViewScreen(
            initialLoadingForTest: false,
            testWebViewBuilder: (_) => const ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pump();

      // Trigger Ctrl+Shift+Alt+F12
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f12);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      // PIN dialog MUST appear first
      expect(find.text('Autentikasi Pengawas'), findsOneWidget);

      // Enter wrong PIN -> rejected
      await tester.enterText(find.byType(TextField), '000000');
      await tester.tap(find.text('Verifikasi'));
      await tester.pumpAndSettle();
      expect(find.textContaining('PIN Pengawas salah'), findsOneWidget);
      expect(find.text('Panel Pengawas Terautentikasi'), findsNothing);

      // Enter valid PIN -> opens release-safe panel with ZERO dev/bypass/unlock options
      await tester.enterText(find.byType(TextField), '654321');
      await tester.tap(find.text('Verifikasi'));
      await tester.pumpAndSettle();

      expect(find.text('Panel Pengawas Terautentikasi'), findsOneWidget);
      expect(find.text('Kunci: Normal (Bebas / Tanpa Kiosk)'), findsNothing);
      expect(find.text('Development Mode'), findsNothing);
      expect(find.text('Bypass Lockdown Window'), findsNothing);
      expect(find.text('Mode Local (Localhost)'), findsNothing);
      expect(find.text('Keluar Darurat'), findsOneWidget);

      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();
    });

    testWidgets('Force Kamera dialog opens immediately without blocking UI, hides UAC under Group Policy, and hides Windows Settings during exam',
        (WidgetTester tester) async {
      EnvConfig.releaseModeOverrideForTest = true;
      final kiosk = KioskSecurityService();
      kiosk.currentMode = AssessmentMode.exam;
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: WebViewScreen(
            initialLoadingForTest: false,
            testWebViewBuilder: (_) => const ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Force Kamera'));
      await tester.pumpAndSettle();

      expect(find.text('Force Kamera & Perbaikan Izin'), findsOneWidget);
      expect(find.textContaining('Group Policy'), findsOneWidget);
      // MUST NOT offer admin UAC button when camera is blocked by Group Policy
      expect(find.textContaining('Admin / UAC'), findsNothing);
      // MUST NOT offer "Buka Pengaturan Privasi Kamera Windows" during active exam!
      expect(find.text('Buka Pengaturan Privasi Kamera Windows'), findsNothing);
      expect(await kiosk.openWindowsCameraPrivacySettings(), isFalse);

      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();

      // Verify elevated-window privacy curtain overlays the portal when UIPI window stays in front
      kiosk.elevatedWindowBlockingNotifier.value =
          'PERINGATAN: Aplikasi administrator/terproteksi (ServerManager.exe) terdeteksi di depan layar.';
      await tester.pump();
      expect(find.text('Sesi Ujian Dijeda Sementara'), findsOneWidget);

      kiosk.elevatedWindowBlockingNotifier.value = null;
      await tester.pump();
      expect(find.text('Sesi Ujian Dijeda Sementara'), findsNothing);
    });
  });
}
