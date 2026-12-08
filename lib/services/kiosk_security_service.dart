import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:win32/win32.dart';
import 'package:window_manager/window_manager.dart';
import '../config/env_config.dart';

enum AssessmentMode {
  normal,      // Browsing / Dashboard - No restrictions
  exam,        // Unified exam mode - ARA Assessment, MS Word, Excel, and PowerPoint allowed
  strictExam,  // Alias/compatibility with exam
  essayExam,   // Alias/compatibility with exam
}

enum WindowAction {
  allow,
  block,
}

class SecurityPolicyEvaluation {
  final WindowAction action;
  final String reason;

  const SecurityPolicyEvaluation(this.action, [this.reason = '']);
  bool get isBlocked => action == WindowAction.block;
  bool get isAllowed => action == WindowAction.allow;
}

class KioskSecurityService with WindowListener {
  static final KioskSecurityService _instance = KioskSecurityService._internal();
  factory KioskSecurityService() => _instance;
  KioskSecurityService._internal();

  static const MethodChannel _kioskHookChannel = MethodChannel('ara_desktop/kiosk_hook');
  static const MethodChannel _mobileChannel = MethodChannel('ara_desktop/mobile_kiosk');
  static const MethodChannel _macChannel = MethodChannel('ara_desktop/macos_kiosk');

  AssessmentMode _currentMode = AssessmentMode.normal;
  AssessmentMode get currentMode => _currentMode;
  @visibleForTesting
  set currentMode(AssessmentMode mode) => _applyModeState(mode);

  /// Updates mode state shared by [setMode] and the test setter.
  /// Leaving the exam (back to Normal) also ends any authorized Office session.
  void _applyModeState(AssessmentMode mode) {
    _currentMode = mode;
    modeNotifier.value = mode;
    _hasRecordedCurrentPauseViolation = false;
    resetWatchdogCache();
    resetBlockedWindowState();
    if (mode == AssessmentMode.normal && isOfficeSessionActive) {
      markOfficeSessionEnded();
    }
  }

  final ValueNotifier<AssessmentMode> modeNotifier = ValueNotifier<AssessmentMode>(AssessmentMode.normal);
  final ValueNotifier<String?> securityAlertNotifier = ValueNotifier<String?>(null);

  /// Non-null while an elevated/admin window (UIPI-protected, e.g. Server Manager)
  /// remains in front of ARA during an exam. WebViewScreen hides the native WebView2 HWND
  /// and shows a blocking privacy curtain until the participant closes it and returns.
  final ValueNotifier<String?> elevatedWindowBlockingNotifier = ValueNotifier<String?>(null);
  VoidCallback? onRefreshRequested;
  VoidCallback? onSupervisorShortcutRequested;

  /// Callback invoked whenever a security/proctoring violation is detected in ARA Desktop/Mobile.
  void Function(String violationType, String violationLabel, String description, String source)? onViolationDetected;
  final Map<String, DateTime> _lastViolationEmitTimes = {};

  bool isManualOverride = false;
  final ValueNotifier<bool> manualOverrideNotifier = ValueNotifier<bool>(false);

  bool isOfficeSessionActive = false;
  int violationCount = 0;
  bool _hasRecordedCurrentPauseViolation = false;
  Timer? _alertClearTimer;

  String get _platformSourceName {
    if (kIsWeb) return 'web';
    if (Platform.isWindows) return 'ara_desktop_windows';
    if (Platform.isMacOS) return 'ara_desktop_macos';
    if (Platform.isAndroid) return 'ara_desktop_android';
    if (Platform.isIOS) return 'ara_desktop_ios';
    return 'ara_desktop';
  }

  void _emitViolation(
    String violationType,
    String violationLabel,
    String description, {
    Duration cooldown = const Duration(seconds: 10),
  }) {
    final now = DateTime.now();
    final lastTime = _lastViolationEmitTimes[violationType];
    if (lastTime != null && now.difference(lastTime) < cooldown) {
      return;
    }
    _lastViolationEmitTimes[violationType] = now;
    try {
      onViolationDetected?.call(
        violationType,
        violationLabel,
        description,
        _platformSourceName,
      );
    } catch (e) {
      debugPrint('[KioskSecurityService] Error in onViolationDetected callback: $e');
    }
  }

  void _showSecurityAlert(String message, {Duration duration = const Duration(seconds: 3)}) {
    securityAlertNotifier.value = message;
    _alertClearTimer?.cancel();
    _alertClearTimer = Timer(duration, () {
      if (securityAlertNotifier.value == message) {
        securityAlertNotifier.value = null;
      }
    });
  }

  void markOfficeSessionStarted() {
    isOfficeSessionActive = true;
    debugPrint('[KioskSecurityService] Office Session Started - App switching allowed for Office.');
    _syncMobileOfficeSession(true);
    _syncMacOfficeSession(true);
  }

  void markOfficeSessionEnded() {
    isOfficeSessionActive = false;
    debugPrint('[KioskSecurityService] Office Session Ended.');
    _syncMobileOfficeSession(false);
    _syncMacOfficeSession(false);
  }

  void _syncMobileOfficeSession(bool active) {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    _mobileChannel.invokeMethod('setOfficeSession', {'active': active}).catchError((Object e) {
      debugPrint('[KioskSecurityService] Failed to sync Office session to mobile native: $e');
    });
  }

  void _syncMacOfficeSession(bool active) {
    if (kIsWeb || !Platform.isMacOS) return;
    _macChannel.invokeMethod('setOfficeSession', {'active': active}).catchError((Object e) {
      debugPrint('[KioskSecurityService] Failed to sync Office session to macOS native: $e');
    });
  }

  Future<void> setPermissionRequestInProgress(bool active) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      await _mobileChannel.invokeMethod('setPermissionRequestInProgress', {'active': active});
    } catch (e) {
      debugPrint('[KioskSecurityService] Failed to setPermissionRequestInProgress: $e');
    }
  }

  void handleAppLifecycleChange(AppLifecycleState state) {
    if (_currentMode == AssessmentMode.normal) return;

    if (state == AppLifecycleState.resumed) {
      // The Office session intentionally persists for the whole exam so the participant can
      // switch back and forth between ARA and Word/Excel/PowerPoint (parity with desktop Alt+Tab).
      // It is cleared only when the mode returns to Normal (see _applyModeState).
      _hasRecordedCurrentPauseViolation = false;
      debugPrint('[KioskSecurityService] App resumed (officeSessionActive: $isOfficeSessionActive).');
      _reapplyMobileImmersiveMode();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      debugPrint('[KioskSecurityService] App paused/hidden.');
      if (!isOfficeSessionActive && !devBypassLockdown && !_hasRecordedCurrentPauseViolation) {
        _hasRecordedCurrentPauseViolation = true;
        violationCount++;
        final msg = 'PERINGATAN: Anda terdeteksi meninggalkan aplikasi ARA Assessment saat ujian! (Pelanggaran ke-$violationCount)';
        debugPrint('[KioskSecurityService] $msg');
        _showSecurityAlert(msg, duration: const Duration(seconds: 4));
        _emitViolation(
          'app_exit',
          'Keluar / Minimize Aplikasi (ARA Desktop/Mobile)',
          msg,
        );
      }
    }
  }

  /// Handles blocked navigation/system events reported by native Android (`MainActivity.kt`)
  /// and iOS (`AppDelegate.swift`).
  void handleMobileBlockedNavigation(String reason) {
    if (devBypassLockdown || _currentMode == AssessmentMode.normal) return;

    switch (reason) {
      case 'back':
        const msg = 'PERINGATAN: Tombol kembali (Back) dinonaktifkan! Anda tidak dapat kembali atau keluar dari aplikasi.';
        debugPrint('[KioskSecurityService] $msg');
        _showSecurityAlert(msg);
        break;

      case 'minimize':
        if (!isOfficeSessionActive) {
          if (!_hasRecordedCurrentPauseViolation) {
            _hasRecordedCurrentPauseViolation = true;
            violationCount++;
          }
          final msg =
              'PERINGATAN: Anda terdeteksi meninggalkan aplikasi ARA Assessment saat ujian! Tombol Minimize / Home diblokir. (Pelanggaran ke-$violationCount)';
          debugPrint('[KioskSecurityService] $msg');
          _showSecurityAlert(msg, duration: const Duration(seconds: 4));
          _emitViolation(
            'app_exit',
            'Keluar / Minimize Aplikasi (ARA Assessment)',
            msg,
          );
        }
        break;

      case 'multi_window':
        violationCount++;
        final msg =
            'PERINGATAN: Mode Split-Screen / Multi-Window dilarang selama ujian! (Pelanggaran ke-$violationCount)';
        debugPrint('[KioskSecurityService] $msg');
        _showSecurityAlert(msg, duration: const Duration(seconds: 4));
        _emitViolation(
          'split_screen',
          'Mode Split-Screen / Multi-Window',
          msg,
        );
        break;

      case 'screenshot':
        violationCount++;
        final msg =
            'PERINGATAN: Tangkapan layar (Screenshot) dilarang selama sesi ujian! (Pelanggaran ke-$violationCount)';
        debugPrint('[KioskSecurityService] $msg');
        _showSecurityAlert(msg, duration: const Duration(seconds: 4));
        _emitViolation(
          'screenshot',
          'Tangkapan Layar (Screenshot)',
          msg,
        );
        break;

      case 'screen_capture':
        violationCount++;
        final msg =
            'PERINGATAN: Perekaman layar / Screen Mirroring dilarang selama sesi ujian! (Pelanggaran ke-$violationCount)';
        debugPrint('[KioskSecurityService] $msg');
        _showSecurityAlert(msg, duration: const Duration(seconds: 4));
        _emitViolation(
          'screen_capture',
          'Perekaman Layar / Screen Mirroring',
          msg,
        );
        break;
    }
  }

  /// Android/iOS may restore the system bars after returning from another app (e.g. Word).
  void _reapplyMobileImmersiveMode() {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    if (devBypassLockdown || _currentMode == AssessmentMode.normal) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky).catchError((Object e) {
      debugPrint('[KioskSecurityService] Failed to re-apply immersive mode: $e');
    });
    _mobileChannel.invokeMethod('setKioskLockdown', {'enabled': true}).catchError((Object e) {
      debugPrint('[KioskSecurityService] Failed to re-apply native kiosk lockdown: $e');
    });
  }

  Timer? _watchdogTimer;
  int _ownProcessId = 0;

  // Watchdog fast-path cache: avoids repeating OpenProcess + QueryFullProcessImageName +
  // GetClassName + GetWindowText + 4 native FFI heap allocations 5x/sec while the user
  // stays inside the exact same verified allowed window (e.g., Word/PowerPoint during essay).
  // Re-verifies every 10 ticks (2 seconds) as defense-in-depth.
  static const int _watchdogReverifyEveryTicks = 10;
  static const int _maxConsecutiveFailedTakeovers = 2;
  static const Duration _nonElevatedRetryCooldown = Duration(milliseconds: 1500);
  static const Duration _elevatedViolationHeartbeat = Duration(seconds: 30);
  int _lastAllowedHwnd = 0;
  int _lastAllowedPid = 0;
  AssessmentMode? _lastAllowedMode;
  int _cachedAllowedTicks = 0;
  Pointer<DWORD>? _pidBuffer;

  @visibleForTesting
  DateTime Function() watchdogNowProvider = DateTime.now;

  // UIPI / uncontrollable window backoff state:
  // - Genuinely elevated/admin windows (UIPI higher-integrity): latch active takeover off
  //   until ARA regains focus, cover exam with privacy curtain, and emit 30s heartbeat violations.
  // - Non-elevated windows (e.g., Chrome during transient titlebar drag/menu): NEVER permanently
  //   latch; apply a bounded 1.5s retry cooldown so normal apps are always minimized once released.
  int _elevatedHwnd = 0;
  int _elevatedPid = 0;
  int _nonElevatedBackoffHwnd = 0;
  int _nonElevatedBackoffPid = 0;
  DateTime? _nonElevatedRetryAfter;
  int _lastAttemptedBlockHwnd = 0;
  int _lastAttemptedBlockPid = 0;
  int _consecutiveFailedTakeovers = 0;
  int _emittedUncontrollableHwnd = 0;
  int _emittedUncontrollablePid = 0;
  DateTime? _lastElevatedHeartbeatAt;
  bool _isBlockInFlight = false;

  @visibleForTesting
  void resetWatchdogCache() {
    _lastAllowedHwnd = 0;
    _lastAllowedPid = 0;
    _lastAllowedMode = null;
    _cachedAllowedTicks = 0;
  }

  @visibleForTesting
  void resetBlockedWindowState() {
    _elevatedHwnd = 0;
    _elevatedPid = 0;
    _nonElevatedBackoffHwnd = 0;
    _nonElevatedBackoffPid = 0;
    _nonElevatedRetryAfter = null;
    _lastAttemptedBlockHwnd = 0;
    _lastAttemptedBlockPid = 0;
    _consecutiveFailedTakeovers = 0;
    _emittedUncontrollableHwnd = 0;
    _emittedUncontrollablePid = 0;
    _lastElevatedHeartbeatAt = null;
    if (elevatedWindowBlockingNotifier.value != null) {
      elevatedWindowBlockingNotifier.value = null;
    }
    // IMPORTANT: Never reset `_isBlockInFlight` here — only `_blockUnauthorizedWindow`'s
    // `finally` block owns `_isBlockInFlight` to prevent concurrent IPC races.
  }

  /// True when `(hwndAddress, pid)` is confirmed UIPI-elevated and currently latched.
  @visibleForTesting
  bool isElevatedWindowLatched({
    required int hwndAddress,
    required int pid,
  }) {
    return hwndAddress != 0 && _elevatedHwnd == hwndAddress && _elevatedPid == pid;
  }

  /// Returns false when `(hwndAddress, pid)` is currently suppressed from active minimize/takeover:
  /// - Elevated (UIPI) windows stay latched until ARA regains focus (no 200ms flicker loop).
  /// - Non-elevated windows pause only for [_nonElevatedRetryCooldown] (1.5s) then retry.
  @visibleForTesting
  bool shouldAttemptActiveTakeover({
    required int hwndAddress,
    required int pid,
  }) {
    if (hwndAddress == 0) return false;
    if (_elevatedHwnd == hwndAddress && _elevatedPid == pid) {
      return false;
    }
    if (_nonElevatedBackoffHwnd == hwndAddress &&
        _nonElevatedBackoffPid == pid &&
        _nonElevatedRetryAfter != null) {
      if (watchdogNowProvider().isBefore(_nonElevatedRetryAfter!)) {
        return false;
      }
      // Cooldown expired -> allow retry against non-elevated window!
      _nonElevatedBackoffHwnd = 0;
      _nonElevatedBackoffPid = 0;
      _nonElevatedRetryAfter = null;
      _consecutiveFailedTakeovers = 0;
    }
    return true;
  }

  /// Updates backoff state after an active block/takeover attempt.
  @visibleForTesting
  void recordTakeoverOutcome({
    required int hwndAddress,
    required int pid,
    required bool elevated,
    required bool foregroundAcquired,
  }) {
    if (hwndAddress == 0) return;
    if (elevated) {
      _elevatedHwnd = hwndAddress;
      _elevatedPid = pid;
      _nonElevatedBackoffHwnd = 0;
      _nonElevatedBackoffPid = 0;
      _nonElevatedRetryAfter = null;
      _lastAttemptedBlockHwnd = hwndAddress;
      _lastAttemptedBlockPid = pid;
      _consecutiveFailedTakeovers = _maxConsecutiveFailedTakeovers;
      return;
    }
    if (foregroundAcquired) {
      resetBlockedWindowState();
      return;
    }
    if (_lastAttemptedBlockHwnd == hwndAddress && _lastAttemptedBlockPid == pid) {
      _consecutiveFailedTakeovers++;
    } else {
      _lastAttemptedBlockHwnd = hwndAddress;
      _lastAttemptedBlockPid = pid;
      _consecutiveFailedTakeovers = 1;
    }
    if (_consecutiveFailedTakeovers >= _maxConsecutiveFailedTakeovers) {
      // Non-elevated window (e.g., hung or mid-titlebar-drag): use bounded cooldown, NEVER permanent latch!
      _nonElevatedBackoffHwnd = hwndAddress;
      _nonElevatedBackoffPid = pid;
      _nonElevatedRetryAfter = watchdogNowProvider().add(_nonElevatedRetryCooldown);
    }
  }

  /// Returns true when a violation should be emitted for an elevated/UIPI window:
  /// once immediately on focus switch, and at most once per [_elevatedViolationHeartbeat] (30s)
  /// if the participant leaves the elevated window open.
  @visibleForTesting
  bool claimUncontrollableWindowViolation({
    required int hwndAddress,
    required int pid,
  }) {
    final now = watchdogNowProvider();
    if (_emittedUncontrollableHwnd == hwndAddress && _emittedUncontrollablePid == pid) {
      if (_lastElevatedHeartbeatAt != null &&
          now.difference(_lastElevatedHeartbeatAt!) < _elevatedViolationHeartbeat) {
        return false;
      }
      _lastElevatedHeartbeatAt = now;
      return true;
    }
    _emittedUncontrollableHwnd = hwndAddress;
    _emittedUncontrollablePid = pid;
    _lastElevatedHeartbeatAt = now;
    return true;
  }

  @visibleForTesting
  bool canSkipCachedAllowedWindow({
    required int hwndAddress,
    required int pid,
    required AssessmentMode mode,
  }) {
    if (hwndAddress == 0 || pid == 0) return false;
    if (hwndAddress == _lastAllowedHwnd &&
        pid == _lastAllowedPid &&
        mode == _lastAllowedMode &&
        _cachedAllowedTicks < _watchdogReverifyEveryTicks - 1) {
      _cachedAllowedTicks++;
      return true;
    }
    return false;
  }

  @visibleForTesting
  void recordAllowedWindowCache({
    required int hwndAddress,
    required int pid,
    required AssessmentMode mode,
  }) {
    _lastAllowedHwnd = hwndAddress;
    _lastAllowedPid = pid;
    _lastAllowedMode = mode;
    _cachedAllowedTicks = 0;
  }

  bool _isDevMode = kDebugMode;
  bool get isDevMode => EnvConfig.isReleaseHardened ? false : _isDevMode;
  set isDevMode(bool val) {
    _isDevMode = EnvConfig.isReleaseHardened ? false : val;
  }

  bool _devBypassLockdown = false;
  bool get devBypassLockdown => EnvConfig.isReleaseHardened ? false : _devBypassLockdown;
  set devBypassLockdown(bool val) {
    _devBypassLockdown = EnvConfig.isReleaseHardened ? false : val;
  }

  Future<void> setManualMode(AssessmentMode mode) async {
    if (EnvConfig.isReleaseHardened && mode == AssessmentMode.normal) {
      debugPrint('[KioskSecurityService] Release hardened: blocked manual unlock to Normal mode.');
      return;
    }
    isManualOverride = true;
    manualOverrideNotifier.value = true;
    debugPrint('[KioskSecurityService] Manual Mode Lock engaged: $mode');
    await setMode(mode);
  }

  void clearManualOverride() {
    isManualOverride = false;
    manualOverrideNotifier.value = false;
    debugPrint('[KioskSecurityService] Manual Mode Lock cleared. Auto-detection resumed.');
  }

  // Allowed executables during development (case-insensitive) - Tools, IDEs, and Terminals
  static final Set<String> _devWhitelist = {
    // IDEs & Code Editors
    'code.exe',
    'cursor.exe',
    'idea64.exe',
    'idea.exe',
    'studio64.exe',
    'devenv.exe',
    'notepad.exe',
    'notepad++.exe',
    'sublime_text.exe',
    'atom.exe',
    // System & Terminals
    'taskmgr.exe',
    'cmd.exe',
    'powershell.exe',
    'pwsh.exe',
    'windowsterminal.exe',
    'wt.exe',
    'bash.exe',
    'git-bash.exe',
    'wsl.exe',
    // Runtimes & Dev Utilities
    'dart.exe',
    'flutter.exe',
    'node.exe',
    'python.exe',
    'php.exe',
    'postman.exe',
    'insomnia.exe',
    'fiddler.exe',
    'wireshark.exe',
    'dbeaver.exe',
    'navicat.exe',
    'heidisql.exe',
  };

  // Office executables + Click-to-Run helpers (ALL require drive-root anchored trusted install paths).
  static const Set<String> _officeExecutables = {
    'winword.exe',
    'excel.exe',
    'powerpnt.exe',
    'wps.exe',
    'et.exe',
    'wpp.exe',
    'soffice.exe',
    'soffice.bin',
    'officeclicktorun.exe',
    'officec2rclient.exe',
    'sdxhelper.exe',
    'msoia.exe',
  };

  // Minimal Windows OS system helpers allowed ONLY from anchored Windows system folders.
  static const Set<String> _windowsSystem32Helpers = {
    'dwm.exe',
    'ctfmon.exe',
  };

  static const Set<String> _windowsSystemAppHelpers = {
    'textinputhost.exe',
    'microsoft.aad.brokerplugin.exe',
  };

  // Allowed executables in exam mode (case-insensitive).
  // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
  // NEVER whitelist searchhost.exe, startmenuexperiencehost.exe, shellexperiencehost.exe,
  // msedgewebview2.exe, consent.exe, or pickerhost.exe globally, and NEVER trust user-writable
  // directories (like %TEMP% or %LOCALAPPDATA%\Kingsoft) for any whitelisted executable.
  final Set<String> _essayWhitelist = {
    ..._officeExecutables,
    ..._windowsSystem32Helpers,
    ..._windowsSystemAppHelpers,
  };

  static final RegExp _driveRootPattern = RegExp(r'^[a-z]:\\');

  /// Verifies that a whitelisted executable runs from a drive-root anchored, admin-protected
  /// system/Office installation folder (prevents `%TEMP%\sdxhelper.exe`,
  /// `C:\Users\...\Desktop\Program Files\Microsoft Office\winword.exe`, or `%LOCALAPPDATA%\Kingsoft\...`).
  @visibleForTesting
  static bool isTrustedWhitelistedExecutablePath(String exeName, String fullPath) {
    final normalized = fullPath.trim().toLowerCase().replaceAll('/', '\\');
    if (normalized.isEmpty) return true;
    if (!_driveRootPattern.hasMatch(normalized)) return false;
    if (normalized.contains(r'\..\') || normalized.endsWith(r'\..')) return false;

    final withoutDrive = normalized.substring(2); // starts with '\'
    final lowerExe = exeName.toLowerCase();

    if (_officeExecutables.contains(lowerExe)) {
      return withoutDrive.startsWith(r'\program files\microsoft office\') ||
          withoutDrive.startsWith(r'\program files (x86)\microsoft office\') ||
          withoutDrive.startsWith(r'\program files\common files\microsoft shared\clicktorun\') ||
          withoutDrive.startsWith(r'\program files (x86)\common files\microsoft shared\clicktorun\') ||
          withoutDrive.startsWith(r'\program files\windowsapps\microsoft.office') ||
          withoutDrive.startsWith(r'\program files\libreoffice\') ||
          withoutDrive.startsWith(r'\program files (x86)\libreoffice\') ||
          withoutDrive.startsWith(r'\program files\wps office\') ||
          withoutDrive.startsWith(r'\program files (x86)\wps office\');
    }
    if (_windowsSystem32Helpers.contains(lowerExe)) {
      return withoutDrive.startsWith(r'\windows\system32\') ||
          withoutDrive.startsWith(r'\windows\syswow64\');
    }
    if (_windowsSystemAppHelpers.contains(lowerExe)) {
      return withoutDrive.startsWith(r'\windows\systemapps\') ||
          withoutDrive.startsWith(r'\windows\system32\') ||
          withoutDrive.startsWith(r'\windows\immersivecontrolpanel\');
    }
    return false;
  }

  /// Backwards-compatible alias for unit tests.
  @visibleForTesting
  static bool isTrustedOfficeExecutablePath(String fullPath) =>
      isTrustedWhitelistedExecutablePath('winword.exe', fullPath);

  Future<Map<String, dynamic>> forceWindowsCameraAccess({bool elevateIfBlocked = false}) async {
    if (kIsWeb || !Platform.isWindows) {
      return const {
        'hkcuAllowed': true,
        'hklmBlocked': false,
        'hklmConsentBlocked': false,
        'groupPolicyBlocked': false,
        'uacCancelled': false,
        'timedOut': false,
        'subkeysUpdated': 0,
      };
    }
    try {
      final raw = await _kioskHookChannel.invokeMethod<dynamic>(
        'forceCameraAccess',
        {'elevateIfBlocked': elevateIfBlocked},
      );
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (e) {
      debugPrint('[KioskSecurityService] Error invoking forceCameraAccess: $e');
    }
    return const {
      'hkcuAllowed': false,
      'hklmBlocked': false,
      'hklmConsentBlocked': false,
      'groupPolicyBlocked': false,
      'uacCancelled': false,
      'timedOut': false,
      'subkeysUpdated': 0,
    };
  }

  Future<String?> showWindowsUtilitiesMenu({required double x, required double y}) async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final selected = await _kioskHookChannel.invokeMethod<String>(
        'showUtilitiesMenu',
        {'x': x, 'y': y},
      );
      if (selected != null && selected.isNotEmpty) {
        return selected;
      }
    } catch (e) {
      debugPrint('[KioskSecurityService] Error showing native Utilities menu: $e');
    }
    return null;
  }

  /// Opens Windows Camera Privacy Settings ONLY outside active exams.
  /// Opening Windows Settings during an exam exposes proxy/time/uninstall/Edge links.
  Future<bool> openWindowsCameraPrivacySettings() async {
    if (kIsWeb || !Platform.isWindows) return false;
    if (_currentMode != AssessmentMode.normal) {
      debugPrint('[KioskSecurityService] Blocked opening Windows Settings during active exam.');
      return false;
    }
    try {
      await _kioskHookChannel.invokeMethod<dynamic>('openWindowsCameraSettings');
      return true;
    } catch (e) {
      debugPrint('[KioskSecurityService] Error opening Windows camera settings: $e');
      return false;
    }
  }

  // Strictly minimal Windows OS desktop/taskbar classes allowed when shell briefly takes focus
  static final Set<String> allowedShellClasses = {
    'Shell_TrayWnd',
    'Shell_SecondaryTrayWnd',
    'Progman',
    'WorkerW',
    'TextInputHost',
  };

  Future<void> _setKioskHook(bool enabled, {bool allowAltTab = false}) async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      await _kioskHookChannel.invokeMethod('setHook', {
        'enabled': enabled,
        'allowAltTab': allowAltTab,
      });
      debugPrint('[KioskSecurityService] Win32 WH_KEYBOARD_LL hook set to: $enabled (allowAltTab: $allowAltTab)');
    } catch (e) {
      debugPrint('[KioskSecurityService] Error invoking kiosk hook: $e');
    }
  }

  Future<void> _setWindowLock(bool locked) async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      await _kioskHookChannel.invokeMethod('setWindowLock', {'locked': locked});
      debugPrint('[KioskSecurityService] Win32 Window Controls Lock set to: $locked');
    } catch (e) {
      debugPrint('[KioskSecurityService] Error invoking setWindowLock: $e');
    }
  }

  Future<void> initialize() async {
    // Initialize dev mode and bypass lockdown state from EnvConfig
    isDevMode = EnvConfig().isDevMode;
    devBypassLockdown = EnvConfig().devBypassLockdown;

    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      windowManager.addListener(this);
      _ownProcessId = _getOwnProcessId();

      // Listen for native Win32 menu commands from C++ runner
      _kioskHookChannel.setMethodCallHandler((call) async {
        if (call.method == 'onOfficeLaunched') {
          final app = call.arguments?.toString() ?? 'office';
          debugPrint('[KioskSecurityService] Office launched: $app');
          if (_currentMode != AssessmentMode.normal) {
            markOfficeSessionStarted();
          }
        } else if (call.method == 'onRefreshRequested') {
          debugPrint('[KioskSecurityService] Native Win32 Menu triggered refresh');
          onRefreshRequested?.call();
        } else if (call.method == 'onSupervisorShortcut') {
          debugPrint('[KioskSecurityService] Native Win32 supervisor shortcut triggered');
          onSupervisorShortcutRequested?.call();
        }
      });
    } else if (!kIsWeb && Platform.isMacOS) {
      windowManager.addListener(this);
      _macChannel.setMethodCallHandler((call) async {
        if (call.method == 'onNavigationBlocked') {
          final args = call.arguments;
          String reason = 'minimize';
          if (args is Map) {
            reason = args['reason']?.toString() ?? 'minimize';
          } else if (args is String) {
            reason = args;
          }
          handleMobileBlockedNavigation(reason);
        } else if (call.method == 'onOfficeLaunched') {
          final app = call.arguments?.toString() ?? 'office';
          debugPrint('[KioskSecurityService] macOS Office launched: $app');
          if (_currentMode != AssessmentMode.normal) {
            markOfficeSessionStarted();
          }
        } else if (call.method == 'onRefreshRequested') {
          debugPrint('[KioskSecurityService] macOS Menu triggered refresh');
          onRefreshRequested?.call();
        }
      });
    } else if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      _mobileChannel.setMethodCallHandler((call) async {
        if (call.method == 'onNavigationBlocked') {
          final args = call.arguments;
          String reason = 'back';
          if (args is Map) {
            reason = args['reason']?.toString() ?? 'back';
          } else if (args is String) {
            reason = args;
          }
          handleMobileBlockedNavigation(reason);
        }
      });

      // In production, initiate exam mode on startup. In dev mode, remain in normal mode.
      if (!isDevMode) {
        await setMode(AssessmentMode.exam);
      }
    }
  }

  void dispose() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _alertClearTimer?.cancel();
    _alertClearTimer = null;
    resetWatchdogCache();
    resetBlockedWindowState();
    if (_pidBuffer != null) {
      calloc.free(_pidBuffer!);
      _pidBuffer = null;
    }
    if (!kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      windowManager.removeListener(this);
    }
  }

  Future<void> exitApp() async {
    debugPrint('[KioskSecurityService] Exiting application cleanly...');
    _stopWatchdog();
    await _setKioskHook(false);
    await _setWindowLock(false);
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      try {
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        await windowManager.setResizable(true);
        await windowManager.setMinimizable(true);
        await windowManager.setMaximizable(true);
        await windowManager.setPreventClose(false);
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setFullScreen(false);
        await windowManager.destroy();
      } catch (e) {
        debugPrint('[KioskSecurityService] Error during exit cleanup: $e');
      }
    } else if (!kIsWeb && Platform.isMacOS) {
      try {
        await _macChannel.invokeMethod('exitApp');
      } catch (e) {
        debugPrint('[KioskSecurityService] Error during macOS exit cleanup: $e');
      }
      exit(0);
    } else if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      try {
        await _mobileChannel.invokeMethod('exitApp');
      } catch (e) {
        debugPrint('[KioskSecurityService] Error during mobile exit cleanup: $e');
      }
      await SystemNavigator.pop();
      return;
    }
    exit(0);
  }

  Future<void> toggleDevBypassLockdown() async {
    if (EnvConfig.isReleaseHardened) {
      debugPrint('[KioskSecurityService] Release hardened: blocked toggleDevBypassLockdown.');
      return;
    }
    devBypassLockdown = !devBypassLockdown;
    EnvConfig().devBypassLockdown = devBypassLockdown;
    debugPrint('[KioskSecurityService] devBypassLockdown is now: $devBypassLockdown');
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      if (devBypassLockdown) {
        await _setKioskHook(false);
        await _setWindowLock(false);
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        await windowManager.setResizable(true);
        await windowManager.setMinimizable(true);
        await windowManager.setMaximizable(true);
        if (await windowManager.isFullScreen()) {
          await windowManager.setFullScreen(false);
        }
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setPreventClose(false);
      } else if (_currentMode == AssessmentMode.exam ||
                 _currentMode == AssessmentMode.strictExam ||
                 _currentMode == AssessmentMode.essayExam) {
        await _setKioskHook(true, allowAltTab: true);
        await _setWindowLock(true);
        await windowManager.setTitleBarStyle(TitleBarStyle.normal);
        await windowManager.setResizable(false);
        await windowManager.setMinimizable(false);
        await windowManager.setMaximizable(false);
        if (await windowManager.isFullScreen()) {
          await windowManager.setFullScreen(false);
        }
        await windowManager.maximize();
        await windowManager.setAlwaysOnTop(false);
      }
    } else if (!kIsWeb && Platform.isMacOS) {
      try {
        await _macChannel.invokeMethod('setKioskLockdown', {'enabled': !devBypassLockdown});
      } catch (e) {
        debugPrint('[KioskSecurityService] Failed to toggle macOS kiosk lockdown: $e');
      }
    } else if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      if (devBypassLockdown) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        try {
          await _mobileChannel.invokeMethod('setKioskLockdown', {'enabled': false});
          await _mobileChannel.invokeMethod('setFlagSecure', {'enabled': false});
        } catch (e) {
          debugPrint('[KioskSecurityService] Failed to disable mobile kiosk lockdown: $e');
        }
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        try {
          await _mobileChannel.invokeMethod('setKioskLockdown', {'enabled': true});
          await _mobileChannel.invokeMethod('setFlagSecure', {'enabled': true});
        } catch (e) {
          debugPrint('[KioskSecurityService] Failed to enable mobile kiosk lockdown: $e');
        }
      }
    }
  }

  int _getOwnProcessId() {
    if (kIsWeb || !Platform.isWindows) return 0;
    try {
      return GetCurrentProcessId();
    } catch (e) {
      debugPrint('[KioskSecurityService] Failed to get own PID: $e');
      return 0;
    }
  }

  Future<void> setMode(AssessmentMode mode) async {
    // On mobile (Android & iOS), Always-On Kiosk remains in AssessmentMode.exam unless
    // explicitly unlocked by a supervisor (isManualOverride) or devBypassLockdown.
    // Desktop (Windows & macOS) freely transitions between normal and exam modes based on route.
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      if (mode == AssessmentMode.normal) {
        if (isOfficeSessionActive) {
          markOfficeSessionEnded();
        }
        if (!isManualOverride && !devBypassLockdown) {
          if (_currentMode == AssessmentMode.normal) {
            mode = AssessmentMode.exam;
          } else {
            return;
          }
        }
      }
    }

    if (_currentMode == mode) return;
    _applyModeState(mode);

    debugPrint('[KioskSecurityService] Switching mode to: $mode (isDevMode: $isDevMode, devBypass: $devBypassLockdown)');

    if (kIsWeb) return;

    if (Platform.isWindows || Platform.isLinux) {
      switch (mode) {
        case AssessmentMode.normal:
          await _setKioskHook(false);
          await _setWindowLock(false);
          _stopWatchdog();
          await windowManager.setTitleBarStyle(TitleBarStyle.normal);
          await windowManager.setResizable(true);
          await windowManager.setMinimizable(true);
          await windowManager.setMaximizable(true);
          await windowManager.setAlwaysOnTop(false);
          if (await windowManager.isFullScreen()) {
            await windowManager.setFullScreen(false);
          }
          await windowManager.setPreventClose(false);
          break;

        case AssessmentMode.exam:
        case AssessmentMode.strictExam:
        case AssessmentMode.essayExam:
          // Unified exam mode:
          // 1. Engage selective keyboard hook (blocks Win/Win+Tab/Win+Shift+S/Win+D/Win+R/Win+E/
          //    Ctrl+Esc/Alt+Esc/Alt+F4/PrintScreen while keeping Alt+Tab active for Word/PPT).
          if (!devBypassLockdown) {
            await _setKioskHook(true, allowAltTab: true);
            await _setWindowLock(true);
            await windowManager.setTitleBarStyle(TitleBarStyle.normal);
            await windowManager.setResizable(false);
            await windowManager.setMinimizable(false);
            await windowManager.setMaximizable(false);
            // Show taskbar: NOT fullscreen, but MAXIMIZED!
            if (await windowManager.isFullScreen()) {
              await windowManager.setFullScreen(false);
            }
            await windowManager.maximize();
            // Don't stay on top so Word, Excel, and PowerPoint can appear over ARA
            await windowManager.setAlwaysOnTop(false);
            await windowManager.setPreventClose(!isDevMode);
          } else {
            await _setKioskHook(false);
            await _setWindowLock(false);
            await windowManager.setTitleBarStyle(TitleBarStyle.normal);
            await windowManager.setResizable(true);
            await windowManager.setMinimizable(true);
            await windowManager.setMaximizable(true);
            await windowManager.setAlwaysOnTop(false);
            await windowManager.setPreventClose(false);
          }
          // Watchdog ALWAYS runs in exam mode to detect app switching & unauthorized windows
          _startWatchdog();
          break;
      }
    } else if (Platform.isMacOS) {
      switch (mode) {
        case AssessmentMode.normal:
          try {
            await _macChannel.invokeMethod('setKioskLockdown', {'enabled': false});
            await windowManager.setPreventClose(false);
            await windowManager.setAlwaysOnTop(false);
          } catch (e) {
            debugPrint('[KioskSecurityService] Failed to unlock macOS kiosk: $e');
          }
          break;

        case AssessmentMode.exam:
        case AssessmentMode.strictExam:
        case AssessmentMode.essayExam:
          try {
            await _macChannel.invokeMethod('setKioskLockdown', {'enabled': !devBypassLockdown});
            await windowManager.setPreventClose(!isDevMode);
          } catch (e) {
            debugPrint('[KioskSecurityService] Failed to lock macOS kiosk: $e');
          }
          break;
      }
    } else if (Platform.isAndroid || Platform.isIOS) {
      switch (mode) {
        case AssessmentMode.normal:
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          try {
            await _mobileChannel.invokeMethod('setKioskLockdown', {'enabled': false});
            await _mobileChannel.invokeMethod('setFlagSecure', {'enabled': false});
          } catch (e) {
            debugPrint('[KioskSecurityService] Failed to unlock mobile kiosk: $e');
          }
          break;

        case AssessmentMode.exam:
        case AssessmentMode.strictExam:
        case AssessmentMode.essayExam:
          // Mobile Kiosk (Android & iOS):
          // 1. Fullscreen sticky immersive mode (hide system status & nav bars)
          await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
          // 2. Enable native kiosk lockdown (Back/Minimize/Recents/Split-Screen/Screen-Capture protection)
          try {
            await _mobileChannel.invokeMethod('setKioskLockdown', {'enabled': !devBypassLockdown});
            await _mobileChannel.invokeMethod('setFlagSecure', {'enabled': !devBypassLockdown});
          } catch (e) {
            debugPrint('[KioskSecurityService] Failed to set mobile kiosk lockdown: $e');
          }
          break;
      }
    }
  }

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    if (kIsWeb || !Platform.isWindows) return;

    // Check foreground application every 200ms for fast detection
    _watchdogTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      _checkForegroundWindow();
    });
  }

  void _stopWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    resetWatchdogCache();
    resetBlockedWindowState();
  }

  void _checkForegroundWindow() {
    if (kIsWeb || !Platform.isWindows) return;
    if (_currentMode == AssessmentMode.normal) return;
    if (_isBlockInFlight) return;

    try {
      final hwnd = GetForegroundWindow();
      if (hwnd.address == 0) return;

      final pProcessId = _pidBuffer ??= calloc<DWORD>();
      pProcessId.value = 0;
      GetWindowThreadProcessId(hwnd, pProcessId);
      final activePid = pProcessId.value;

      // Handle PID == 0 separately: never treat as our own process (prevents fail-open latch reset).
      if (activePid == 0) {
        return;
      }

      // If active process is our own application, everything is valid — reset any UIPI latch & curtain
      final isOwnProcess = activePid == _ownProcessId;
      if (isOwnProcess) {
        resetBlockedWindowState();
        return;
      }

      // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-flutter-performance-and-webview2/SKILL.md):
      // Fast-path skip when the exact same verified allowed HWND + PID remains foreground
      // (e.g., WINWORD.EXE / POWERPNT.EXE), re-verifying every 2s as defense-in-depth.
      if (canSkipCachedAllowedWindow(
        hwndAddress: hwnd.address,
        pid: activePid,
        mode: _currentMode,
      )) {
        return;
      }

      // If this exact (HWND, PID) is already latched as elevated/UIPI-protected, do NOT spam
      // minimize/AttachThreadInput every 200ms — only check 30s periodic violation heartbeat.
      if (!shouldAttemptActiveTakeover(hwndAddress: hwnd.address, pid: activePid)) {
        if (isElevatedWindowLatched(hwndAddress: hwnd.address, pid: activePid) &&
            claimUncontrollableWindowViolation(hwndAddress: hwnd.address, pid: activePid)) {
          final label = elevatedWindowBlockingNotifier.value ?? 'Aplikasi administrator masih terbuka';
          violationCount++;
          _emitViolation(
            'unauthorized_app',
            'Aplikasi Terproteksi Masih Terbuka',
            '$label (Pelanggaran ke-$violationCount)',
            cooldown: const Duration(seconds: 25),
          );
        }
        return;
      }

      final processFullPath = _getProcessFullPath(activePid);
      final processExe = _extractExeName(processFullPath).toLowerCase();
      final className = _getWindowClassName(hwnd);
      // Lazy Win32 queries: only check GW_OWNER for WebView2 #32770 dialogs, and only query
      // GetWindowText if a blocked elevated process has an empty executable path.
      final isOwnedByOwnProcess =
          (processExe == 'msedgewebview2.exe' && className == '#32770')
              ? _isWindowOwnedByOwnProcess(hwnd)
              : false;

      final evaluation = evaluateWindowPolicy(
        mode: _currentMode,
        processExe: processExe,
        processFullPath: processFullPath,
        className: className,
        windowTitle: '',
        isOwnProcess: isOwnProcess,
        isOwnedByOwnProcess: isOwnedByOwnProcess,
        isDevBypass: devBypassLockdown,
      );

      if (evaluation.isBlocked) {
        resetWatchdogCache();
        final windowTitle = processExe.isEmpty ? _getWindowTitle(hwnd) : '';
        final displayName = processExe.isNotEmpty
            ? processExe
            : (windowTitle.isNotEmpty ? windowTitle : (className.isNotEmpty ? className : 'Aplikasi Sistem Terproteksi'));
        unawaited(_blockUnauthorizedWindow(hwnd, activePid, displayName, evaluation.reason));
      } else {
        // Clicking the Taskbar (explorer.exe Shell_TrayWnd) must NOT dismiss the elevated-window
        // privacy curtain while an admin window remains visible beside ARA; only reset once
        // foreground genuinely returns to ARA (above) or a verified allowed Office application.
        if (processExe != 'explorer.exe' && processExe.isNotEmpty) {
          resetBlockedWindowState();
        }
        recordAllowedWindowCache(
          hwndAddress: hwnd.address,
          pid: activePid,
          mode: _currentMode,
        );
      }
    } catch (e) {
      debugPrint('[KioskSecurityService] Error checking foreground window: $e');
    }
  }

  String _getWindowClassName(HWND hwnd) {
    if (hwnd.address == 0) return '';
    final buffer = wsalloc(256);
    try {
      final res = GetClassName(hwnd, buffer, 256);
      return res.value > 0 ? buffer.toDartString() : '';
    } catch (_) {
      return '';
    } finally {
      calloc.free(buffer);
    }
  }

  String _getWindowTitle(HWND hwnd) {
    if (hwnd.address == 0) return '';
    final buffer = wsalloc(256);
    try {
      final res = GetWindowText(hwnd, buffer, 256);
      return res.value > 0 ? buffer.toDartString() : '';
    } catch (_) {
      return '';
    } finally {
      calloc.free(buffer);
    }
  }

  SecurityPolicyEvaluation evaluateWindowPolicy({
    required AssessmentMode mode,
    required String processExe,
    required String className,
    required String windowTitle,
    required bool isOwnProcess,
    required bool isDevBypass,
    String processFullPath = '',
    bool isOwnedByOwnProcess = false,
  }) {
    if (isOwnProcess) {
      return const SecurityPolicyEvaluation(WindowAction.allow, 'Own process');
    }

    final lowerExe = processExe.toLowerCase();

    if (!EnvConfig.isReleaseHardened && isDevMode && isDevBypass && _devWhitelist.contains(lowerExe)) {
      return const SecurityPolicyEvaluation(WindowAction.allow, 'Dev whitelist bypass');
    }

    // 1. Handle Empty Executable (Elevated/Admin Processes like Device Manager, Regedit, MMC, Server Manager)
    if (lowerExe.isEmpty) {
      if (allowedShellClasses.contains(className)) {
        return const SecurityPolicyEvaluation(WindowAction.allow, 'System shell infrastructure');
      }
      return SecurityPolicyEvaluation(
        WindowAction.block,
        'Aplikasi sistem atau elevated ($className) diblokir! Aplikasi dengan hak administrator tidak diizinkan selama ujian.',
      );
    }

    // 2. Unified Exam Mode: trusted Office apps and minimal shell only; everything else blocked
    if (mode == AssessmentMode.exam ||
        mode == AssessmentMode.strictExam ||
        mode == AssessmentMode.essayExam) {
      // Handle explorer.exe via STRICT allowlist (blocks File Explorer, Run in ANY language,
      // Task View / MultitaskingViewFrame, Taskbar flyouts, etc.)
      if (lowerExe == 'explorer.exe') {
        if (allowedShellClasses.contains(className)) {
          return const SecurityPolicyEvaluation(WindowAction.allow, 'Windows shell infrastructure');
        }
        if (className == 'CabinetWClass' || className == 'ExploreWClass') {
          return const SecurityPolicyEvaluation(
            WindowAction.block,
            'File Explorer diblokir! Anda tidak diizinkan membuka folder/file selama sesi ujian.',
          );
        }
        if (className == '#32770') {
          return const SecurityPolicyEvaluation(
            WindowAction.block,
            'Kotak dialog Run diblokir selama sesi ujian!',
          );
        }
        return SecurityPolicyEvaluation(
          WindowAction.block,
          'Jendela shell Windows ($className) diblokir selama sesi ujian.',
        );
      }

      // Allow native file upload picker dialog ONLY when directly owned by ARA's own window
      if (lowerExe == 'msedgewebview2.exe' && className == '#32770' && isOwnedByOwnProcess) {
        return const SecurityPolicyEvaluation(WindowAction.allow, 'Own WebView2 modal dialog');
      }

      final isWhitelisted = _essayWhitelist.contains(lowerExe);
      if (isWhitelisted) {
        if (processFullPath.isNotEmpty &&
            !isTrustedWhitelistedExecutablePath(lowerExe, processFullPath)) {
          return SecurityPolicyEvaluation(
            WindowAction.block,
            'Aplikasi "$lowerExe" dari lokasi tidak resmi diblokir! Hanya aplikasi resmi di direktori sistem/Office terproteksi yang diizinkan.',
          );
        }
        return const SecurityPolicyEvaluation(WindowAction.allow, 'Exam whitelist');
      }

      return SecurityPolicyEvaluation(
        WindowAction.block,
        'Aplikasi "$lowerExe" diblokir! Pada sesi ujian, hanya Microsoft Word, Excel, dan PowerPoint yang diizinkan.',
      );
    }

    return const SecurityPolicyEvaluation(WindowAction.allow, 'Normal mode');
  }

  bool _isWindowOwnedByOwnProcess(HWND hwnd) {
    if (hwnd.address == 0 || _ownProcessId <= 0) return false;
    try {
      final ownerRes = GetWindow(hwnd, GW_OWNER);
      final owner = ownerRes.value;
      if (owner.address == 0) return false;
      final ownerPidBuf = calloc<DWORD>();
      try {
        GetWindowThreadProcessId(owner, ownerPidBuf);
        return ownerPidBuf.value == _ownProcessId;
      } finally {
        calloc.free(ownerPidBuf);
      }
    } catch (_) {
      return false;
    }
  }

  String _extractExeName(String fullPath) {
    if (fullPath.isEmpty) return '';
    final parts = fullPath.split(Platform.pathSeparator);
    return parts.isNotEmpty ? parts.last : fullPath;
  }

  String _getProcessFullPath(int pid) {
    if (pid <= 0) return '';
    var fullPath = '';

    final openResult = OpenProcess(
      PROCESS_QUERY_LIMITED_INFORMATION,
      false,
      pid,
    );

    if (openResult.error == ERROR_SUCCESS) {
      final hProcess = openResult.value;
      final buffer = wsalloc(MAX_PATH);
      final size = calloc<DWORD>()..value = MAX_PATH;

      try {
        final queryResult = QueryFullProcessImageName(
          hProcess,
          PROCESS_NAME_WIN32,
          buffer,
          size,
        );
        if (queryResult.value) {
          fullPath = buffer.toDartString();
        }
      } finally {
        calloc.free(buffer);
        calloc.free(size);
        CloseHandle(hProcess);
      }
    }
    return fullPath;
  }

  Future<void> _blockUnauthorizedWindow(
    HWND hwnd,
    int targetPid,
    String exeName,
    String alertMessage,
  ) async {
    if (_isBlockInFlight) return;
    _isBlockInFlight = true;
    try {
      debugPrint('[KioskSecurityService] Unauthorized app detected: $exeName (pid=$targetPid). Evaluating privilege and reclaiming focus...');

      bool elevated = false;
      bool foregroundAcquired = false;

      // 1. Delegate to native Win32 runner which checks Token Integrity Level (UIPI) BEFORE
      //    calling ShowWindowAsync / PostMessage / AttachThreadInput so elevated admin windows
      //    (e.g. Server Manager, MMC) never cause a 200ms flicker/focus-fighting loop.
      try {
        final raw = await _kioskHookChannel.invokeMethod<dynamic>(
          'blockUnauthorizedWindow',
          {'hwnd': hwnd.address, 'pid': targetPid},
        );
        if (raw is Map) {
          elevated = raw['elevated'] == true;
          foregroundAcquired = raw['foregroundAcquired'] == true;
        }
      } catch (e) {
        debugPrint('[KioskSecurityService] Native blockUnauthorizedWindow failed ($e); falling back to async minimize.');
        try {
          PostMessage(hwnd, WM_SYSCOMMAND, const WPARAM(SC_MINIMIZE), const LPARAM(0));
          // IMPORTANT: Always use ShowWindowAsync (non-blocking) for cross-process HWNDs so
          // a frozen/hung external window can never hang ARA Assessment.
          ShowWindowAsync(hwnd, SW_MINIMIZE);
        } catch (_) {}
      }

      recordTakeoverOutcome(
        hwndAddress: hwnd.address,
        pid: targetPid,
        elevated: elevated,
        foregroundAcquired: foregroundAcquired,
      );

      if (elevated) {
        final uipiMsg =
            'PERINGATAN: Aplikasi administrator/terproteksi ($exeName) terdeteksi di depan layar. '
            'Tutup atau minimize jendela tersebut untuk melanjutkan ujian.';
        // Keep a persistent privacy curtain (hiding WebView2 HWND) while elevated window is open!
        elevatedWindowBlockingNotifier.value = uipiMsg;
        _showSecurityAlert(uipiMsg, duration: const Duration(seconds: 10));

        if (claimUncontrollableWindowViolation(hwndAddress: hwnd.address, pid: targetPid)) {
          violationCount++;
          _emitViolation(
            'unauthorized_app',
            'Membuka Aplikasi Terlarang ($exeName)',
            '$uipiMsg (Proses: $exeName, Pelanggaran ke-$violationCount)',
            cooldown: const Duration(seconds: 5),
          );
        }
        return;
      }

      // 2. Trigger UI warning alert with deduplicated auto-clear timer
      _showSecurityAlert(alertMessage, duration: const Duration(seconds: 3));

      // 3. Emit violation with per-process cooldown so the 200ms watchdog doesn't spam
      final throttleKey = 'unauthorized_app:${exeName.toLowerCase()}';
      final now = DateTime.now();
      final lastBlock = _lastViolationEmitTimes[throttleKey];
      if (lastBlock == null || now.difference(lastBlock) >= const Duration(seconds: 10)) {
        _lastViolationEmitTimes[throttleKey] = now;
        violationCount++;
        _emitViolation(
          'unauthorized_app',
          'Membuka Aplikasi Terlarang ($exeName)',
          '$alertMessage (Proses: $exeName, Pelanggaran ke-$violationCount)',
          cooldown: const Duration(seconds: 5),
        );
      }
    } finally {
      _isBlockInFlight = false;
    }
  }

  @override
  void onWindowBlur() {
    // Watchdog handles active window verification
  }

  @override
  void onWindowClose() async {
    if (isDevMode) {
      debugPrint('[KioskSecurityService] Dev mode: Window close requested, exiting cleanly.');
      await exitApp();
      return;
    }

    if (_currentMode != AssessmentMode.normal) {
      const msg = 'Ujian sedang berlangsung! Aplikasi tidak dapat ditutup.';
      _showSecurityAlert(msg, duration: const Duration(seconds: 3));
      violationCount++;
      _emitViolation(
        'app_exit',
        'Percobaan Menutup Aplikasi Saat Ujian',
        '$msg (Pelanggaran ke-$violationCount)',
      );
    } else {
      await exitApp();
    }
  }
}
