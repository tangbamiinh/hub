import 'dart:convert';

import 'package:Kelivo/core/models/assistant.dart';
import 'package:Kelivo/features/home/services/local_tools_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('app.shizuku_bridge');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const androidAssistant = Assistant(
    id: 'a',
    name: 'A',
    localToolIds: [LocalToolNames.deviceShell, LocalToolNames.shizukuStatus],
  );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  String statusJson({bool running = true, String permission = 'granted'}) =>
      jsonEncode({
        'supported': true,
        'installed': true,
        'running': running,
        'uid': 2000,
        'version': 135,
        'permission': permission,
        'rationale': false,
        'serviceConnected': false,
      });

  test('Shizuku tools are registered, Android-only and approval-gated', () {
    expect(LocalToolNames.all, contains(LocalToolNames.deviceShell));
    expect(LocalToolNames.all, contains(LocalToolNames.shizukuStatus));
    expect(
      LocalToolNames.requiresUserApproval,
      contains(LocalToolNames.deviceShell),
    );
    expect(
      LocalToolNames.requiresUserApproval,
      isNot(contains(LocalToolNames.shizukuStatus)),
    );

    final shell = LocalToolsService.definitionFor(LocalToolNames.deviceShell);
    final function = shell['function'] as Map<String, dynamic>;
    expect(function['name'], LocalToolNames.deviceShell);
    final parameters = function['parameters'] as Map<String, dynamic>;
    expect(parameters['required'], ['command']);

    final status = LocalToolsService.definitionFor(
      LocalToolNames.shizukuStatus,
    );
    expect(
      (status['function'] as Map<String, dynamic>)['name'],
      LocalToolNames.shizukuStatus,
    );

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(
      LocalToolsService.isAvailableOnThisPlatform(LocalToolNames.deviceShell),
      isTrue,
    );

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(
      LocalToolsService.isAvailableOnThisPlatform(LocalToolNames.deviceShell),
      isFalse,
    );
    expect(
      LocalToolsService.isAvailableOnThisPlatform(LocalToolNames.shizukuStatus),
      isFalse,
    );
  });

  test('device_shell runs a command when Shizuku is ready', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'status') return statusJson();
      expect(call.method, 'exec');
      final args = jsonDecode(call.arguments as String) as Map;
      expect(args['command'], 'id');
      expect(args['timeoutMs'], 5000);
      return jsonEncode({
        'exitCode': 0,
        'stdout': 'uid=2000(shell) gid=2000(shell)',
        'stderr': '',
        'timedOut': false,
        'truncated': false,
        'durationMs': 12,
      });
    });

    final raw = await LocalToolsService.tryHandleToolCall(
      LocalToolNames.deviceShell,
      {'command': 'id', 'timeout_ms': 5000},
      androidAssistant,
    );

    expect(raw, isNotNull);
    final result = jsonDecode(raw!) as Map<String, dynamic>;
    expect(result['exitCode'], 0);
    expect(result['stdout'], contains('uid=2000(shell)'));
    expect(result['timedOut'], isFalse);
    expect(calls, ['status', 'exec']);
  });

  test('device_shell asks for permission once when it is denied', () async {
    var granted = false;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'status':
          return statusJson(permission: granted ? 'granted' : 'denied');
        case 'requestPermission':
          granted = true;
          return jsonEncode({'granted': true});
        case 'exec':
          return jsonEncode({
            'exitCode': 0,
            'stdout': 'ok',
            'stderr': '',
            'timedOut': false,
            'truncated': false,
            'durationMs': 5,
          });
      }
      fail('unexpected call ${call.method}');
    });

    final raw = await LocalToolsService.tryHandleToolCall(
      LocalToolNames.deviceShell,
      {'command': 'echo ok'},
      androidAssistant,
    );

    final result = jsonDecode(raw!) as Map<String, dynamic>;
    expect(result['stdout'], 'ok');
    expect(calls, ['status', 'requestPermission', 'status', 'exec']);
    expect(calls.where((c) => c == 'requestPermission').length, 1);
  });

  test(
    'denied permission and stopped Shizuku return model-readable errors',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') return statusJson(permission: 'denied');
        if (call.method == 'requestPermission') {
          return jsonEncode({'granted': false, 'error': 'permission_timeout'});
        }
        fail('exec must not run without permission');
      });

      final denied =
          jsonDecode(
                (await LocalToolsService.tryHandleToolCall(
                  LocalToolNames.deviceShell,
                  {'command': 'id'},
                  androidAssistant,
                ))!,
              )
              as Map<String, dynamic>;
      expect(denied['error'], 'shizuku_permission_denied');
      expect(denied['detail'], 'permission_timeout');

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') return statusJson(running: false);
        fail('no other call is valid when Shizuku is stopped');
      });

      final stopped =
          jsonDecode(
                (await LocalToolsService.tryHandleToolCall(
                  LocalToolNames.deviceShell,
                  {'command': 'id'},
                  androidAssistant,
                ))!,
              )
              as Map<String, dynamic>;
      expect(stopped['error'], 'shizuku_not_running');

      final missing =
          jsonDecode(
                (await LocalToolsService.tryHandleToolCall(
                  LocalToolNames.deviceShell,
                  {'command': '   '},
                  androidAssistant,
                ))!,
              )
              as Map<String, dynamic>;
      expect(missing['error'], 'invalid_arguments');
    },
  );

  test('shizuku_status reports the bridge state', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'status');
      return statusJson();
    });

    final result =
        jsonDecode(
              (await LocalToolsService.tryHandleToolCall(
                LocalToolNames.shizukuStatus,
                const {},
                androidAssistant,
              ))!,
            )
            as Map<String, dynamic>;

    expect(result['installed'], isTrue);
    expect(result['running'], isTrue);
    expect(result['ready'], isTrue);
    expect(result['permission'], 'granted');
    expect(result['uid'], 2000);
  });

  test('disabled tool is never executed', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      fail('a disabled tool must not reach the bridge');
    });
    const disabled = Assistant(id: 'b', name: 'B');

    final result = await LocalToolsService.tryHandleToolCall(
      LocalToolNames.deviceShell,
      {'command': 'id'},
      disabled,
    );
    expect(result, isNull);
  });
}
