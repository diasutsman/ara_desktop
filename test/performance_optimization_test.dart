import 'package:ara_desktop/services/assessment_detector.dart';
import 'package:ara_desktop/services/file_logger.dart';
import 'package:ara_desktop/services/kiosk_security_service.dart';
import 'package:ara_desktop/ui/webview_screen.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Server Load Resilience — Retry Backoff & Jitter', () {
    test('attempt 1 delay stays within 1500ms..3000ms bounds with jitter', () {
      final minDelay = WebViewScreen.computeAutoRetryDelay(1, jitterFraction: 0.0);
      final midDelay = WebViewScreen.computeAutoRetryDelay(1, jitterFraction: 0.5);
      final maxDelay = WebViewScreen.computeAutoRetryDelay(1, jitterFraction: 1.0);

      expect(minDelay, const Duration(milliseconds: 1500));
      expect(midDelay, const Duration(milliseconds: 2250));
      expect(maxDelay, const Duration(milliseconds: 3000));
    });

    test('attempt 2+ delay backs off to 3500ms..6000ms and clamps out-of-range jitter', () {
      final minDelay = WebViewScreen.computeAutoRetryDelay(2, jitterFraction: -0.5);
      final maxDelay = WebViewScreen.computeAutoRetryDelay(2, jitterFraction: 2.0);

      expect(minDelay, const Duration(milliseconds: 3500));
      expect(maxDelay, const Duration(milliseconds: 6000));
      expect(maxDelay, greaterThan(WebViewScreen.computeAutoRetryDelay(1, jitterFraction: 1.0)));
    });
  });

  group('Server Load Resilience — Zero Duplicate Violation POSTs', () {
    test('skips direct Dart HTTP fallback when JS bridge succeeded and app is resumed', () {
      expect(
        WebViewScreen.shouldSendDirectViolationFallback(
          jsBridgeSucceeded: true,
          isAppPaused: false,
        ),
        isFalse,
      );
    });

    test('uses direct Dart HTTP fallback when JS bridge failed or app is paused', () {
      expect(
        WebViewScreen.shouldSendDirectViolationFallback(
          jsBridgeSucceeded: false,
          isAppPaused: false,
        ),
        isTrue,
      );
      expect(
        WebViewScreen.shouldSendDirectViolationFallback(
          jsBridgeSucceeded: true,
          isAppPaused: true,
        ),
        isTrue,
      );
      expect(
        WebViewScreen.shouldSendDirectViolationFallback(
          jsBridgeSucceeded: false,
          isAppPaused: true,
        ),
        isTrue,
      );
    });
  });

  group('Client Disk/CPU Resilience — Console Filtering & FileLogger Guards', () {
    test('release mode logs only ERROR and WARNING WebView console messages', () {
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.ERROR,
          isDebugOrDev: false,
        ),
        isTrue,
      );
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.WARNING,
          isDebugOrDev: false,
        ),
        isTrue,
      );
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.LOG,
          isDebugOrDev: false,
        ),
        isFalse,
      );
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.DEBUG,
          isDebugOrDev: false,
        ),
        isFalse,
      );
    });

    test('debug or dev mode logs all WebView console levels', () {
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.LOG,
          isDebugOrDev: true,
        ),
        isTrue,
      );
      expect(
        WebViewScreen.shouldLogWebViewConsole(
          ConsoleMessageLevel.DEBUG,
          isDebugOrDev: true,
        ),
        isTrue,
      );
    });

    test('FileLogger flushes only when dirty and enforces 5MB daily cap', () {
      expect(FileLogger.shouldFlushSink(hasPendingWrites: false), isFalse);
      expect(FileLogger.shouldFlushSink(hasPendingWrites: true), isTrue);

      expect(FileLogger.exceedsDailyCap(0), isFalse);
      expect(FileLogger.exceedsDailyCap(FileLogger.maxDailyLogBytes - 1), isFalse);
      expect(FileLogger.exceedsDailyCap(FileLogger.maxDailyLogBytes), isTrue);
      expect(FileLogger.exceedsDailyCap(FileLogger.maxDailyLogBytes + 1024), isTrue);
    });
  });

  group('Win32 Kiosk Watchdog Fast-Path HWND Cache', () {
    late KioskSecurityService kiosk;

    setUp(() {
      kiosk = KioskSecurityService();
      kiosk.currentMode = AssessmentMode.normal;
      kiosk.resetWatchdogCache();
    });

    tearDown(() {
      kiosk.currentMode = AssessmentMode.normal;
      kiosk.resetWatchdogCache();
    });

    test('skips repeated FFI lookups for cached allowed window and re-verifies on 10th tick', () {
      const hwnd = 0x00123456;
      const pid = 4242;

      // Cold cache cannot skip
      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: hwnd,
          pid: pid,
          mode: AssessmentMode.exam,
        ),
        isFalse,
      );

      kiosk.recordAllowedWindowCache(
        hwndAddress: hwnd,
        pid: pid,
        mode: AssessmentMode.exam,
      );

      // Next 9 ticks (1..9) hit the fast-path cache
      for (int i = 0; i < 9; i++) {
        expect(
          kiosk.canSkipCachedAllowedWindow(
            hwndAddress: hwnd,
            pid: pid,
            mode: AssessmentMode.exam,
          ),
          isTrue,
          reason: 'Tick ${i + 1} should hit fast-path cache',
        );
      }

      // 10th tick (2s defense-in-depth interval) forces full Win32 re-verification
      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: hwnd,
          pid: pid,
          mode: AssessmentMode.exam,
        ),
        isFalse,
      );
    });

    test('invalidates cache on HWND, PID, or AssessmentMode change', () {
      kiosk.recordAllowedWindowCache(
        hwndAddress: 0x100,
        pid: 1111,
        mode: AssessmentMode.exam,
      );

      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: 0x200,
          pid: 1111,
          mode: AssessmentMode.exam,
        ),
        isFalse,
      );
      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: 0x100,
          pid: 2222,
          mode: AssessmentMode.exam,
        ),
        isFalse,
      );
      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: 0x100,
          pid: 1111,
          mode: AssessmentMode.normal,
        ),
        isFalse,
      );

      // Switching KioskSecurityService mode resets the watchdog cache automatically
      kiosk.currentMode = AssessmentMode.exam;
      expect(
        kiosk.canSkipCachedAllowedWindow(
          hwndAddress: 0x100,
          pid: 1111,
          mode: AssessmentMode.exam,
        ),
        isFalse,
      );
    });
  });

  group('AssessmentDetector Injected Script Optimization Contracts', () {
    test('uses diffed localStorage, document.hidden skip, and MutationObserver', () {
      const script = AssessmentDetector.injectedScript;
      expect(script, contains('function setStorageIfChanged'));
      expect(script, contains('document.hidden'));
      expect(script, contains('MutationObserver'));
      expect(script, contains('window.__araDetectorInstalled'));
    });
  });
}
