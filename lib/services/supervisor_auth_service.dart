import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import '../config/env_config.dart';

enum SupervisorPinVerificationStatus {
  notConfigured,
  lockedOut,
  invalidPin,
  verified,
}

class SupervisorPinVerificationResult {
  final SupervisorPinVerificationStatus status;
  final int remainingAttempts;
  final Duration? lockoutRemaining;

  const SupervisorPinVerificationResult({
    required this.status,
    this.remainingAttempts = 0,
    this.lockoutRemaining,
  });

  bool get isVerified => status == SupervisorPinVerificationStatus.verified;
}

/// Release-hardened supervisor authentication gate.
///
/// IMPORTANT (DO NOT OVERWRITE - see .agents/skills/ara-desktop-repo-knowledge/SKILL.md):
/// - Never embed a hardcoded plaintext fallback PIN or read PINs from user-writable `.env` files.
/// - In release builds, the supervisor panel is completely disabled unless a 64-char SHA-256
///   hex digest is injected at compile time via `--dart-define=ARA_SUPERVISOR_PIN_HASH=<hex>`.
/// - Even when authenticated in release builds, the panel MUST NOT expose dev mode, lockdown
///   bypass, localhost switching, or unrestricted normal-mode unlock.
class SupervisorAuthService {
  static final SupervisorAuthService _instance = SupervisorAuthService._internal();
  factory SupervisorAuthService() => _instance;
  SupervisorAuthService._internal();

  static const String _compiledPinHash = String.fromEnvironment(
    'ARA_SUPERVISOR_PIN_HASH',
    defaultValue: '',
  );
  static const String _compiledPinSalt = String.fromEnvironment(
    'ARA_SUPERVISOR_PIN_SALT',
    defaultValue: 'ara-supervisor-v1',
  );

  static const int pbkdf2Iterations = 100000;
  static const int maxAttemptsBeforeLockout = 5;
  static const List<Duration> _lockoutDurations = <Duration>[
    Duration(seconds: 60),
    Duration(seconds: 120),
    Duration(seconds: 300),
  ];

  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _pbkdf2Pattern = RegExp(r'^pbkdf2_sha256\$(\d+)\$([0-9a-fA-F]{64})$');

  @visibleForTesting
  static String? pinHashOverrideForTest;

  @visibleForTesting
  static String? pinSaltOverrideForTest;

  /// Monotonic elapsed-ms provider so advancing the Windows wall clock cannot bypass lockout.
  @visibleForTesting
  int Function() monotonicMsProvider = _defaultMonotonicMs;

  static final Stopwatch _monotonicClock = Stopwatch()..start();
  static int _defaultMonotonicMs() => _monotonicClock.elapsedMilliseconds;

  int _failedAttempts = 0;
  int _lockoutTier = 0;
  int? _lockedUntilMonotonicMs;

  String get _effectivePinHash {
    bool isTestOrDebug = false;
    assert(() {
      isTestOrDebug = true;
      return true;
    }());
    final raw = (isTestOrDebug && pinHashOverrideForTest != null)
        ? pinHashOverrideForTest!
        : _compiledPinHash;
    return raw.trim().toLowerCase();
  }

  String get _effectivePinSalt {
    bool isTestOrDebug = false;
    assert(() {
      isTestOrDebug = true;
      return true;
    }());
    return (isTestOrDebug && pinSaltOverrideForTest != null)
        ? pinSaltOverrideForTest!
        : _compiledPinSalt;
  }

  /// True when a valid compile-time PIN hash was provisioned at build time.
  /// Accepts PBKDF2-HMAC-SHA256 (`pbkdf2_sha256$<iterations>$<64-hex>`) or legacy 64-hex SHA-256.
  bool get isReleasePinConfigured {
    final hash = _effectivePinHash;
    return _pbkdf2Pattern.hasMatch(hash) || _sha256HexPattern.hasMatch(hash);
  }

  /// True when opening the supervisor panel is allowed in the current build mode.
  ///
  /// - In Release builds (`EnvConfig.isReleaseHardened`): ONLY allowed when a compile-time
  ///   PIN hash is configured (and still requires PIN entry every time).
  /// - In Debug builds: allowed for local developer diagnostics.
  bool get isSupervisorPanelEnabled {
    if (EnvConfig.isReleaseHardened) {
      return isReleasePinConfigured;
    }
    return true;
  }

  /// True when entering the supervisor panel must pass the PIN challenge first.
  bool get requiresPin => EnvConfig.isReleaseHardened;

  Duration? get currentLockoutRemaining {
    final lockedUntilMs = _lockedUntilMonotonicMs;
    if (lockedUntilMs == null) return null;
    final remainingMs = lockedUntilMs - monotonicMsProvider();
    if (remainingMs <= 0) {
      _lockedUntilMonotonicMs = null;
      return null;
    }
    return Duration(milliseconds: remainingMs);
  }

  /// Computes a strong PBKDF2-HMAC-SHA256 verifier (`pbkdf2_sha256$<iter>$<64-hex>`)
  /// expected by `--dart-define=ARA_SUPERVISOR_PIN_HASH`.
  static String computeSaltedPinHash(
    String pin, {
    String salt = _compiledPinSalt,
    int iterations = pbkdf2Iterations,
  }) {
    final derivedHex = pbkdf2HmacSha256Hex(
      password: pin,
      salt: salt,
      iterations: iterations,
    );
    return 'pbkdf2_sha256\$$iterations\$$derivedHex';
  }

  SupervisorPinVerificationResult? _checkPreconditions() {
    if (!isReleasePinConfigured) {
      return const SupervisorPinVerificationResult(
        status: SupervisorPinVerificationStatus.notConfigured,
      );
    }
    final lockoutRemaining = currentLockoutRemaining;
    if (lockoutRemaining != null) {
      return SupervisorPinVerificationResult(
        status: SupervisorPinVerificationStatus.lockedOut,
        lockoutRemaining: lockoutRemaining,
      );
    }
    return null;
  }

  /// Async PIN verification that offloads high-iteration PBKDF2-HMAC-SHA256 to a background
  /// Isolate so verifying a supervisor PIN NEVER stalls Flutter's UI/Win32 thread or WH_KEYBOARD_LL.
  Future<SupervisorPinVerificationResult> verifyPinAsync(String candidatePin) async {
    final blocked = _checkPreconditions();
    if (blocked != null) return blocked;

    final trimmed = candidatePin.trim();
    final configured = _effectivePinHash;
    final salt = _effectivePinSalt;
    bool matched = false;
    if (trimmed.isNotEmpty) {
      final pbkdf2Match = _pbkdf2Pattern.firstMatch(configured);
      if (pbkdf2Match != null) {
        final iterations = int.tryParse(pbkdf2Match.group(1)!) ?? pbkdf2Iterations;
        final expectedHex = pbkdf2Match.group(2)!.toLowerCase();
        if (iterations >= 1000 && iterations <= 1000000) {
          final derivedHex = iterations > 5000
              ? await Isolate.run(
                  () => pbkdf2HmacSha256Hex(password: trimmed, salt: salt, iterations: iterations),
                )
              : pbkdf2HmacSha256Hex(password: trimmed, salt: salt, iterations: iterations);
          matched = _constantTimeEquals(derivedHex, expectedHex);
        }
      } else if (_sha256HexPattern.hasMatch(configured)) {
        matched = _constantTimeEquals(sha256Hex('$salt:$trimmed'), configured);
      }
    }
    return _applyVerificationOutcome(matched);
  }

  SupervisorPinVerificationResult verifyPin(String candidatePin) {
    final blocked = _checkPreconditions();
    if (blocked != null) return blocked;

    final trimmed = candidatePin.trim();
    final configured = _effectivePinHash;
    final salt = _effectivePinSalt;
    bool matched = false;
    if (trimmed.isNotEmpty) {
      final pbkdf2Match = _pbkdf2Pattern.firstMatch(configured);
      if (pbkdf2Match != null) {
        final iterations = int.tryParse(pbkdf2Match.group(1)!) ?? pbkdf2Iterations;
        final expectedHex = pbkdf2Match.group(2)!.toLowerCase();
        if (iterations >= 1000 && iterations <= 1000000) {
          final derivedHex = pbkdf2HmacSha256Hex(
            password: trimmed,
            salt: salt,
            iterations: iterations,
          );
          matched = _constantTimeEquals(derivedHex, expectedHex);
        }
      } else if (_sha256HexPattern.hasMatch(configured)) {
        matched = _constantTimeEquals(sha256Hex('$salt:$trimmed'), configured);
      }
    }
    return _applyVerificationOutcome(matched);
  }

  SupervisorPinVerificationResult _applyVerificationOutcome(bool matched) {
    if (matched) {
      _failedAttempts = 0;
      _lockoutTier = 0;
      _lockedUntilMonotonicMs = null;
      return const SupervisorPinVerificationResult(
        status: SupervisorPinVerificationStatus.verified,
        remainingAttempts: maxAttemptsBeforeLockout,
      );
    }

    _failedAttempts++;
    if (_failedAttempts >= maxAttemptsBeforeLockout) {
      final tierIndex = _lockoutTier.clamp(0, _lockoutDurations.length - 1);
      final duration = _lockoutDurations[tierIndex];
      _lockedUntilMonotonicMs = monotonicMsProvider() + duration.inMilliseconds;
      _failedAttempts = 0;
      if (_lockoutTier < _lockoutDurations.length - 1) {
        _lockoutTier++;
      }
      return SupervisorPinVerificationResult(
        status: SupervisorPinVerificationStatus.lockedOut,
        remainingAttempts: 0,
        lockoutRemaining: duration,
      );
    }

    return SupervisorPinVerificationResult(
      status: SupervisorPinVerificationStatus.invalidPin,
      remainingAttempts: maxAttemptsBeforeLockout - _failedAttempts,
    );
  }

  @visibleForTesting
  void resetState() {
    _failedAttempts = 0;
    _lockoutTier = 0;
    _lockedUntilMonotonicMs = null;
    monotonicMsProvider = _defaultMonotonicMs;
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  /// Pure-Dart RFC 6234 SHA-256 hex digest (zero external package dependency).
  static String sha256Hex(String input) {
    final bytes = utf8.encode(input);
    final digest = _sha256Bytes(Uint8List.fromList(bytes));
    return _bytesToHex(digest);
  }

  /// Pure-Dart RFC 2898 PBKDF2-HMAC-SHA256 (32-byte derived key as 64-char lowercase hex).
  /// Reuses preallocated scratch buffers across all 100k iterations (~6 heap allocs total vs ~1.2M).
  static String pbkdf2HmacSha256Hex({
    required String password,
    required String salt,
    int iterations = pbkdf2Iterations,
  }) {
    final passBytes = Uint8List.fromList(utf8.encode(password));
    final saltBytes = utf8.encode(salt);
    final block1 = Uint8List(saltBytes.length + 4)
      ..setRange(0, saltBytes.length, saltBytes);
    block1[saltBytes.length + 3] = 1; // INT(1) big-endian

    const blockSize = 64;
    final keyPad = Uint8List(blockSize);
    if (passBytes.length > blockSize) {
      final hashed = _sha256Bytes(passBytes);
      keyPad.setRange(0, hashed.length, hashed);
    } else {
      keyPad.setRange(0, passBytes.length, passBytes);
    }
    final innerPad = Uint8List(blockSize);
    final outerPad = Uint8List(blockSize);
    for (var i = 0; i < blockSize; i++) {
      innerPad[i] = keyPad[i] ^ 0x36;
      outerPad[i] = keyPad[i] ^ 0x5c;
    }

    final wScratch = Uint32List(64);
    final innerScratch = Uint8List(blockSize + 32);
    innerScratch.setRange(0, blockSize, innerPad);
    final outerScratch = Uint8List(blockSize + 32);
    outerScratch.setRange(0, blockSize, outerPad);
    final padded96 = Uint8List(128);
    final padded96Bd = ByteData.sublistView(padded96);
    final u = Uint8List(32);

    // Iteration 1 uses salt || INT(1) (arbitrary length)
    final firstInner = Uint8List(blockSize + block1.length)
      ..setRange(0, blockSize, innerPad)
      ..setRange(blockSize, blockSize + block1.length, block1);
    final firstInnerHash = _sha256Bytes(firstInner, wScratch: wScratch);
    outerScratch.setRange(blockSize, blockSize + 32, firstInnerHash);
    _sha256Fixed96(outerScratch, u, padded96, padded96Bd, wScratch);

    final out = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      innerScratch.setRange(blockSize, blockSize + 32, u);
      _sha256Fixed96(innerScratch, u, padded96, padded96Bd, wScratch);
      outerScratch.setRange(blockSize, blockSize + 32, u);
      _sha256Fixed96(outerScratch, u, padded96, padded96Bd, wScratch);
      for (var j = 0; j < 32; j++) {
        out[j] ^= u[j];
      }
    }
    return _bytesToHex(out);
  }

  static void _sha256Fixed96(
    Uint8List input96,
    Uint8List out32,
    Uint8List padded128,
    ByteData paddedBd,
    Uint32List w,
  ) {
    padded128.setRange(0, 96, input96);
    padded128[96] = 0x80;
    padded128.fillRange(97, 120, 0);
    paddedBd.setUint32(120, 0, Endian.big);
    paddedBd.setUint32(124, 96 * 8, Endian.big);
    _sha256CompressBlocks(paddedBd, 128, w, out32);
  }

  static String _bytesToHex(Uint8List bytes) {
    final sb = StringBuffer();
    for (final byte in bytes) {
      sb.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static const List<int> _k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  static Uint8List _sha256Bytes(Uint8List data, {Uint32List? wScratch}) {
    final bitLength = data.length * 8;
    final paddedLength = ((data.length + 9 + 63) ~/ 64) * 64;
    final padded = Uint8List(paddedLength);
    padded.setRange(0, data.length, data);
    padded[data.length] = 0x80;

    final bd = ByteData.sublistView(padded);
    final highBits = bitLength ~/ 0x100000000;
    final lowBits = bitLength & 0xFFFFFFFF;
    bd.setUint32(paddedLength - 8, highBits, Endian.big);
    bd.setUint32(paddedLength - 4, lowBits, Endian.big);

    final out = Uint8List(32);
    _sha256CompressBlocks(bd, paddedLength, wScratch ?? Uint32List(64), out);
    return out;
  }

  static void _sha256CompressBlocks(
    ByteData bd,
    int paddedLength,
    Uint32List w,
    Uint8List out,
  ) {
    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;

    int rotr(int x, int n) => ((x >>> n) | ((x << (32 - n)) & 0xFFFFFFFF)) & 0xFFFFFFFF;

    for (var offset = 0; offset < paddedLength; offset += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = bd.getUint32(offset + i * 4, Endian.big);
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
        final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xFFFFFFFF;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xFFFFFFFF;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xFFFFFFFF;
      }

      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
      h5 = (h5 + f) & 0xFFFFFFFF;
      h6 = (h6 + g) & 0xFFFFFFFF;
      h7 = (h7 + h) & 0xFFFFFFFF;
    }

    final outBd = ByteData.sublistView(out);
    outBd.setUint32(0, h0, Endian.big);
    outBd.setUint32(4, h1, Endian.big);
    outBd.setUint32(8, h2, Endian.big);
    outBd.setUint32(12, h3, Endian.big);
    outBd.setUint32(16, h4, Endian.big);
    outBd.setUint32(20, h5, Endian.big);
    outBd.setUint32(24, h6, Endian.big);
    outBd.setUint32(28, h7, Endian.big);
  }
}
