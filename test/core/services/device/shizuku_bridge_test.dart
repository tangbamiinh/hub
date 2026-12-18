import 'dart:convert';

import 'package:Kelivo/core/services/device/shizuku_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test.shizuku_bridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late ShizukuBridge bridge;

  setUp(() {
    bridge = ShizukuBridge(channel: channel, platform: TargetPlatform.android);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('status parses a granted adb-mode payload', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'status');
      return jsonEncode({
        'supported': true,
        'installed': true,
        'running': true,
        'uid': 2000,
        'version': 135,
        'permission': 'granted',
        'rationale': false,
        'serviceConnected': true,
      });
    });

    final status = await bridge.status();

    expect(status.installed, isTrue);
    expect(status.running, isTrue);
    expect(status.uid, 2000);
    expect(status.version, 135);
    expect(status.permission, ShizukuPermission.granted);
    expect(status.serviceConnected, isTrue);
    expect(status.ready, isTrue);
  });

  test(
    'status without a binder reports unknown permission and is not ready',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return jsonEncode({
          'supported': true,
          'installed': true,
          'running': false,
          'permission': 'unknown',
          'serviceConnected': false,
        });
      });

      final status = await bridge.status();

      expect(status.installed, isTrue);
      expect(status.running, isFalse);
      expect(status.permission, ShizukuPermission.unknown);
      expect(status.uid, isNull);
      expect(status.ready, isFalse);
    },
  );

  test('missing host channel degrades to unavailable', () async {
    final status = await bridge.status();
    expect(status.installed, isFalse);
    expect(status.ready, isFalse);

    final result = await bridge.exec('id');
    expect(result.ok, isFalse);
    expect(result.error, 'no_result');
  });

  test('non-android platform never reaches the host', () async {
    final desktop = ShizukuBridge(
      channel: channel,
      platform: TargetPlatform.linux,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      fail('channel must not be called on a non-Android platform');
    });

    expect(desktop.supported, isFalse);
    expect((await desktop.status()).ready, isFalse);
    expect((await desktop.exec('id')).error, 'unsupported');
    expect((await desktop.requestPermission()).error, 'unsupported');
  });

  test('requestPermission forwards the dialog outcome', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'requestPermission');
      return jsonEncode({'granted': true});
    });

    final granted = await bridge.requestPermission();
    expect(granted.granted, isTrue);
    expect(granted.error, isNull);

    messenger.setMockMethodCallHandler(channel, (call) async {
      return jsonEncode({'granted': false, 'error': 'shizuku_not_running'});
    });

    final denied = await bridge.requestPermission();
    expect(denied.granted, isFalse);
    expect(denied.error, 'shizuku_not_running');
  });

  test('exec sends command and timeout then parses output', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'exec');
      final args = jsonDecode(call.arguments as String) as Map;
      expect(args['command'], 'pm list packages | wc -l');
      expect(args['timeoutMs'], 5000);
      return jsonEncode({
        'exitCode': 0,
        'stdout': '451',
        'stderr': '',
        'timedOut': false,
        'truncated': false,
        'durationMs': 42,
      });
    });

    final result = await bridge.exec(
      'pm list packages | wc -l',
      timeoutMs: 5000,
    );

    expect(result.ok, isTrue);
    expect(result.exitCode, 0);
    expect(result.stdout, '451');
    expect(result.durationMs, 42);
  });

  test('exec surfaces timeouts, non-zero exits and bridge errors', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return jsonEncode({
        'exitCode': -1,
        'stdout': 'partial',
        'stderr': '',
        'timedOut': true,
        'truncated': false,
        'durationMs': 15000,
      });
    });
    final timeout = await bridge.exec('sleep 60');
    expect(timeout.timedOut, isTrue);
    expect(timeout.ok, isFalse);
    expect(timeout.stdout, 'partial');

    messenger.setMockMethodCallHandler(channel, (call) async {
      return jsonEncode({
        'exitCode': 1,
        'stdout': '',
        'stderr': 'permission denied',
        'timedOut': false,
        'truncated': false,
        'durationMs': 3,
      });
    });
    final failed = await bridge.exec('ls /data/data');
    expect(failed.ok, isFalse);
    expect(failed.stderr, 'permission denied');

    messenger.setMockMethodCallHandler(channel, (call) async {
      return jsonEncode({'error': 'shizuku_permission_denied'});
    });
    final denied = await bridge.exec('id');
    expect(denied.ok, isFalse);
    expect(denied.error, 'shizuku_permission_denied');
  });
}
