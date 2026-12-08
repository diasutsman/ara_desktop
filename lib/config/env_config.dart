import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

enum AppTargetMode {
  local,
  production,
}

class EnvConfig {
  static final EnvConfig _instance = EnvConfig._internal();
  factory EnvConfig() => _instance;
  EnvConfig._internal();

  static const String defaultProductionUrl = 'https://ara-assessment.com/assess';
  static const String defaultLocalDesktopUrl = 'http://localhost/new_ara';
  static const String defaultLocalMobileUrl = 'http://192.168.100.7/new_ara';

  /// Test-only override to simulate `kReleaseMode` hardening in debug unit/widget tests.
  /// Stripped completely in Release AOT builds via `assert(...)`.
  @visibleForTesting
  static bool? releaseModeOverrideForTest;

  /// True in all Release builds. Cannot be bypassed at runtime or via `.env`.
  static bool get isReleaseHardened {
    bool isDebugOrTest = false;
    assert(() {
      isDebugOrTest = true;
      return true;
    }());
    if (isDebugOrTest && releaseModeOverrideForTest != null) {
      return releaseModeOverrideForTest!;
    }
    return kReleaseMode;
  }

  /// ValueNotifier for current server target mode (Local vs Production)
  final ValueNotifier<AppTargetMode> targetModeNotifier =
      ValueNotifier<AppTargetMode>(AppTargetMode.production);

  /// ValueNotifier for whether dev mode is enabled
  final ValueNotifier<bool> devModeNotifier = ValueNotifier<bool>(kDebugMode);

  /// ValueNotifier for whether window lockdown bypass is active
  final ValueNotifier<bool> bypassLockdownNotifier = ValueNotifier<bool>(false);

  AppTargetMode get targetMode =>
      isReleaseHardened ? AppTargetMode.production : targetModeNotifier.value;
  set targetMode(AppTargetMode mode) {
    targetModeNotifier.value =
        isReleaseHardened ? AppTargetMode.production : mode;
  }

  bool get isDevMode => isReleaseHardened ? false : devModeNotifier.value;
  set isDevMode(bool val) {
    devModeNotifier.value = isReleaseHardened ? false : val;
  }

  bool get devBypassLockdown =>
      isReleaseHardened ? false : bypassLockdownNotifier.value;
  set devBypassLockdown(bool val) {
    bypassLockdownNotifier.value = isReleaseHardened ? false : val;
  }

  bool _recordViolationsInDev = true;
  bool get recordViolationsInDev =>
      isReleaseHardened ? true : _recordViolationsInDev;
  set recordViolationsInDev(bool val) {
    _recordViolationsInDev = isReleaseHardened ? true : val;
  }

  String productionUrl = defaultProductionUrl;
  String localDesktopUrl = defaultLocalDesktopUrl;
  String localMobileUrl = defaultLocalMobileUrl;
  String? customLocalUrl;

  /// Loads configuration from `.env` in non-release builds only.
  ///
  /// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
  /// Release builds NEVER read `.env` from disk because `%LOCALAPPDATA%\Programs` is
  /// user-writable. All security and target flags are compiled into AOT constants.
  Future<void> initialize() async {
    if (isReleaseHardened) {
      targetModeNotifier.value = AppTargetMode.production;
      devModeNotifier.value = false;
      bypassLockdownNotifier.value = false;
      _recordViolationsInDev = true;
      productionUrl = defaultProductionUrl;
      customLocalUrl = null;
      debugPrint(
        '[EnvConfig] Release hardened mode -> ignoring .env; '
        'Mode: PRODUCTION, DevMode: false, BypassLockdown: false, Current URL: $currentUrl',
      );
      return;
    }

    // Non-release local development builds read `.env` directly from disk if present
    // (never bundled into `pubspec.yaml` assets so Release AssetManifest.bin never lists `.env`).
    if (!kIsWeb) {
      try {
        final envFile = File('.env');
        if (await envFile.exists()) {
          final contents = await envFile.readAsString();
          dotenv.loadFromString(envString: contents);
          debugPrint('[EnvConfig] Loaded local dev .env from disk');
        } else {
          debugPrint('[EnvConfig] No local .env file found; using safe dev defaults.');
        }
      } catch (e) {
        debugPrint('[EnvConfig] Warning: local .env could not be loaded ($e). Using safe defaults.');
      }
    }

    // 1. Resolve Target Mode: 'local' vs 'production' (debug/dev builds only)
    final modeStr = (dotenv.maybeGet('APP_MODE') ?? 'local').toLowerCase().trim();
    if (modeStr == 'local' || modeStr == 'localhost' || modeStr == 'dev') {
      targetModeNotifier.value = AppTargetMode.local;
    } else {
      targetModeNotifier.value = AppTargetMode.production;
    }

    // 2. Resolve Dev Mode (debug/dev builds only)
    final devModeStr = dotenv.maybeGet('DEV_MODE');
    if (devModeStr != null) {
      devModeNotifier.value = devModeStr.toLowerCase().trim() == 'true' || devModeStr.trim() == '1';
    } else {
      final appEnv = dotenv.maybeGet('APP_ENV')?.toLowerCase().trim();
      devModeNotifier.value = appEnv == 'development' || kDebugMode;
    }

    // 3. Resolve Dev Bypass Lockdown (default false to keep proctoring watchdog active)
    final bypassStr = dotenv.maybeGet('DEV_BYPASS_LOCKDOWN');
    if (bypassStr != null) {
      bypassLockdownNotifier.value = bypassStr.toLowerCase().trim() == 'true' || bypassStr.trim() == '1';
    } else {
      bypassLockdownNotifier.value = false;
    }

    // 4. Resolve Dev Violations Recording (default true)
    final recordViolationsStr = dotenv.maybeGet('DEV_RECORD_VIOLATIONS');
    if (recordViolationsStr != null) {
      _recordViolationsInDev = recordViolationsStr.toLowerCase().trim() == 'true' || recordViolationsStr.trim() == '1';
    } else {
      _recordViolationsInDev = true;
    }

    // 5. Target URLs (hardcode production URL to https://ara-assessment.com/assess)
    productionUrl = defaultProductionUrl;
    localDesktopUrl = dotenv.maybeGet('LOCAL_URL_DESKTOP')?.trim() ?? defaultLocalDesktopUrl;
    localMobileUrl = dotenv.maybeGet('LOCAL_URL_MOBILE')?.trim() ?? defaultLocalMobileUrl;
    customLocalUrl = dotenv.maybeGet('LOCAL_URL')?.trim();

    debugPrint('[EnvConfig] Initialized -> Mode: ${targetMode.name.toUpperCase()}, DevMode: $isDevMode, BypassLockdown: $devBypassLockdown, Current URL: $currentUrl');
  }

  /// Returns the appropriate local URL depending on platform
  String get localUrl {
    if (customLocalUrl != null && customLocalUrl!.isNotEmpty) {
      return customLocalUrl!;
    }
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      return localMobileUrl;
    }
    return localDesktopUrl;
  }

  /// Returns the current active base URL
  String get currentUrl {
    if (isReleaseHardened) {
      return defaultProductionUrl;
    }
    switch (targetMode) {
      case AppTargetMode.local:
        return localUrl;
      case AppTargetMode.production:
        return productionUrl;
    }
  }

  bool get isLocal => !isReleaseHardened && targetMode == AppTargetMode.local;
  bool get isProduction => isReleaseHardened || targetMode == AppTargetMode.production;

  /// Switch mode between local and production (blocked in Release builds)
  void toggleMode() {
    if (isReleaseHardened) return;
    if (targetMode == AppTargetMode.local) {
      targetMode = AppTargetMode.production;
    } else {
      targetMode = AppTargetMode.local;
    }
  }
}
