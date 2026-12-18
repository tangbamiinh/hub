import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Permission state of this app in Shizuku.
enum ShizukuPermission { granted, denied, unknown }

/// Snapshot of the Shizuku install, binder and user-service state.
@immutable
class ShizukuStatus {
  const ShizukuStatus({
    required this.installed,
    required this.running,
    required this.permission,
    required this.rationale,
    required this.serviceConnected,
    this.uid,
    this.version,
  });

  /// Nothing is known: not Android, or the host has no bridge yet.
  static const ShizukuStatus unavailable = ShizukuStatus(
    installed: false,
    running: false,
    permission: ShizukuPermission.unknown,
    rationale: false,
    serviceConnected: false,
  );

  /// The Shizuku app (`moe.shizuku.privileged.api`) is installed.
  final bool installed;

  /// The Shizuku server binder is alive.
  final bool running;

  /// Linux uid of the Shizuku server: 2000 for adb mode, 0 for root mode.
  final int? uid;

  /// Shizuku server API version.
  final int? version;

  final ShizukuPermission permission;

  /// Shizuku suggests showing a rationale before requesting permission.
  final bool rationale;

  /// The user service process is bound.
  final bool serviceConnected;

  /// The bridge can run commands only when the binder is alive and granted.
  bool get ready => running && permission == ShizukuPermission.granted;

  factory ShizukuStatus.fromMap(Map<String, dynamic> map) => ShizukuStatus(
    installed: map['installed'] == true,
    running: map['running'] == true,
    uid: (map['uid'] as num?)?.toInt(),
    version: (map['version'] as num?)?.toInt(),
    permission: switch (map['permission']) {
      'granted' => ShizukuPermission.granted,
      'denied' => ShizukuPermission.denied,
      _ => ShizukuPermission.unknown,
    },
    rationale: map['rationale'] == true,
    serviceConnected: map['serviceConnected'] == true,
  );
}

/// Outcome of one shell command run with the Shizuku server identity.
@immutable
class ShizukuShellResult {
  const ShizukuShellResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.timedOut,
    required this.truncated,
    required this.durationMs,
    this.error,
  });

  factory ShizukuShellResult.fromMap(Map<String, dynamic> map) =>
      ShizukuShellResult(
        exitCode: (map['exitCode'] as num?)?.toInt() ?? -1,
        stdout: map['stdout'] as String? ?? '',
        stderr: map['stderr'] as String? ?? '',
        timedOut: map['timedOut'] == true,
        truncated: map['truncated'] == true,
        durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
        error: map['error'] as String?,
      );

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;

  /// At least one stream reached the 64 KiB cap.
  final bool truncated;
  final int durationMs;

  /// Bridge-level failure (`shizuku_not_running`, ...), not a command error.
  final String? error;

  bool get ok => error == null && !timedOut && exitCode == 0;
}

/// Dart client for the native Shizuku bridge (`app.shizuku_bridge`).
///
/// See docs/shizuku-bridge.md. The bridge never requests permission on its
/// own: call [requestPermission] only from an explicit user action.
class ShizukuBridge {
  ShizukuBridge({MethodChannel? channel, TargetPlatform? platform})
    : _channel = channel ?? const MethodChannel(channelName),
      _platformOverride = platform;

  static const String channelName = 'app.shizuku_bridge';

  static final ShizukuBridge instance = ShizukuBridge();

  final MethodChannel _channel;
  final TargetPlatform? _platformOverride;

  TargetPlatform get _platform => _platformOverride ?? defaultTargetPlatform;

  bool get supported => !kIsWeb && _platform == TargetPlatform.android;

  Future<ShizukuStatus> status() async {
    if (!supported) return ShizukuStatus.unavailable;
    final raw = await _invoke('status');
    if (raw == null || raw.isEmpty) return ShizukuStatus.unavailable;
    final decoded = _decode(raw);
    if (decoded == null) return ShizukuStatus.unavailable;
    return ShizukuStatus.fromMap(decoded);
  }

  /// Shows the Shizuku permission dialog and reports the user's choice.
  ///
  /// Returns `{'granted': bool, 'error': String?}` as [ShizukuPermissionResult].
  Future<ShizukuPermissionResult> requestPermission() async {
    if (!supported) {
      return const ShizukuPermissionResult(
        granted: false,
        error: 'unsupported',
      );
    }
    final raw = await _invoke('requestPermission');
    final decoded = raw == null ? null : _decode(raw);
    if (decoded == null) {
      return const ShizukuPermissionResult(granted: false, error: 'no_result');
    }
    return ShizukuPermissionResult(
      granted: decoded['granted'] == true,
      error: decoded['error'] as String?,
    );
  }

  /// Runs [command] through `/system/bin/sh -c` as the Shizuku server user.
  Future<ShizukuShellResult> exec(
    String command, {
    int timeoutMs = 15000,
  }) async {
    if (!supported) {
      return const ShizukuShellResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        timedOut: false,
        truncated: false,
        durationMs: 0,
        error: 'unsupported',
      );
    }
    // The host decodes one JSON string, like the other app.device_tools calls.
    final raw = await _invoke(
      'exec',
      jsonEncode({'command': command, 'timeoutMs': timeoutMs}),
    );
    final decoded = raw == null ? null : _decode(raw);
    if (decoded == null) {
      return const ShizukuShellResult(
        exitCode: -1,
        stdout: '',
        stderr: '',
        timedOut: false,
        truncated: false,
        durationMs: 0,
        error: 'no_result',
      );
    }
    return ShizukuShellResult.fromMap(decoded);
  }

  Future<String?> _invoke(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<String>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Map<String, dynamic>? _decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Fall through to null: a malformed payload is the same as no payload.
    }
    return null;
  }
}

/// Result of [ShizukuBridge.requestPermission].
@immutable
class ShizukuPermissionResult {
  const ShizukuPermissionResult({required this.granted, this.error});

  final bool granted;
  final String? error;
}
