import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Mirrors every `debugPrint` line into a daily log file on desktop so field issues
/// (blank WebView, Office launch, kiosk watchdog blocks) can be diagnosed after the fact.
///
/// Windows: %LOCALAPPDATA%\ARA Assessment\logs\ara_YYYY-MM-DD.log (kept 7 days).
class FileLogger {
  FileLogger._();

  static const int maxDailyLogBytes = 5 * 1024 * 1024; // 5 MB daily cap
  static const Duration flushInterval = Duration(seconds: 5);

  static IOSink? _sink;
  static Timer? _flushTimer;
  static bool _hasPendingWrites = false;
  static int _writtenBytes = 0;

  @visibleForTesting
  static bool shouldFlushSink({required bool hasPendingWrites}) => hasPendingWrites;

  @visibleForTesting
  static bool exceedsDailyCap(int currentBytes, {int cap = maxDailyLogBytes}) =>
      currentBytes >= cap;

  static String? get logDirectory {
    if (kIsWeb) return null;
    if (Platform.isWindows) {
      final base = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
      return '$base\\ARA Assessment\\logs';
    }
    if (Platform.isMacOS || Platform.isLinux) {
      final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
      return '$home/.ara_assessment/logs';
    }
    return null;
  }

  static void install() {
    final dirPath = logDirectory;
    if (dirPath == null || _sink != null) return;
    try {
      final dir = Directory(dirPath)..createSync(recursive: true);
      _pruneOldLogs(dir);
      final now = DateTime.now();
      final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final file = File('${dir.path}${Platform.pathSeparator}ara_$day.log');
      _writtenBytes = file.existsSync() ? file.lengthSync() : 0;
      _sink = file.openWrite(mode: FileMode.append);
      final header =
          '===== ARA start ${now.toIso8601String()} pid=$pid os=${Platform.operatingSystemVersion} =====';
      _sink!.writeln(header);
      _writtenBytes += header.length + 1;
      _hasPendingWrites = true;

      final original = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        // In Release desktop builds no console is attached; skip debugPrintThrottled overhead.
        if (!kReleaseMode) {
          original(message, wrapWidth: wrapWidth);
        }
        if (_sink == null || exceedsDailyCap(_writtenBytes)) return;
        try {
          final line = '${DateTime.now().toIso8601String()} $message';
          _sink?.writeln(line);
          _writtenBytes += line.length + 1;
          _hasPendingWrites = true;
          _scheduleFlush();
        } catch (_) {}
      };
      _scheduleFlush();
    } catch (e) {
      debugPrint('[FileLogger] install failed: $e');
    }
  }

  // IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-flutter-performance-and-webview2/SKILL.md):
  // Arm a one-shot flush timer ONLY when new log lines are buffered (zero idle periodic wakeups).
  static void _scheduleFlush() {
    if (_flushTimer != null || !shouldFlushSink(hasPendingWrites: _hasPendingWrites)) {
      return;
    }
    _flushTimer = Timer(flushInterval, () {
      _flushTimer = null;
      if (!shouldFlushSink(hasPendingWrites: _hasPendingWrites)) return;
      _hasPendingWrites = false;
      _sink?.flush().catchError((Object _) {});
    });
  }

  static void _pruneOldLogs(Directory dir) {
    try {
      final cutoff = DateTime.now().subtract(const Duration(days: 7));
      for (final entity in dir.listSync()) {
        if (entity is File && entity.path.endsWith('.log') && entity.statSync().modified.isBefore(cutoff)) {
          entity.deleteSync();
        }
      }
    } catch (_) {}
  }

  static Future<void> close() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    _hasPendingWrites = false;
    try {
      await _sink?.flush();
      await _sink?.close();
    } catch (_) {}
    _sink = null;
  }
}
