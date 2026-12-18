import 'package:Kelivo/core/services/device/shizuku_bridge.dart';
import 'package:Kelivo/features/settings/pages/shizuku_settings_page.dart';
import 'package:Kelivo/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _notInstalled = ShizukuStatus(
  installed: false,
  running: false,
  permission: ShizukuPermission.unknown,
  rationale: false,
  serviceConnected: false,
);

const _notRunning = ShizukuStatus(
  installed: true,
  running: false,
  permission: ShizukuPermission.unknown,
  rationale: false,
  serviceConnected: false,
);

const _denied = ShizukuStatus(
  installed: true,
  running: true,
  uid: 2000,
  version: 13,
  permission: ShizukuPermission.denied,
  rationale: true,
  serviceConnected: false,
);

const _ready = ShizukuStatus(
  installed: true,
  running: true,
  uid: 2000,
  version: 13,
  permission: ShizukuPermission.granted,
  rationale: false,
  serviceConnected: true,
);

Future<void> _pump(
  WidgetTester tester, {
  required ShizukuStatus status,
  bool loading = false,
  String? diagnostics,
  VoidCallback? onGrant,
  VoidCallback? onRunTest,
}) async {
  tester.view.physicalSize = const Size(900, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ShizukuSettingsView(
        status: status,
        loading: loading,
        busy: false,
        diagnostics: diagnostics,
        onRefresh: () {},
        onGrant: onGrant ?? () {},
        onRunTest: onRunTest ?? () {},
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('not installed explains what to install', (tester) async {
    await _pump(tester, status: _notInstalled);

    expect(
      find.text('Shizuku is not installed. Install the Shizuku app first.'),
      findsOneWidget,
    );
    expect(find.text('Grant access'), findsNothing);
    expect(find.text('Run test command'), findsNothing);
  });

  testWidgets('stopped server offers no grant or test row', (tester) async {
    await _pump(tester, status: _notRunning);

    expect(find.textContaining('server is not running'), findsOneWidget);
    expect(find.text('Grant access'), findsNothing);
    expect(find.text('Run test command'), findsNothing);
  });

  testWidgets('permission needed shows the grant row and calls it', (
    tester,
  ) async {
    var granted = 0;
    await _pump(tester, status: _denied, onGrant: () => granted++);

    expect(
      find.textContaining('Grant access so the assistant'),
      findsOneWidget,
    );
    expect(find.text('Run test command'), findsNothing);
    await tester.tap(find.text('Grant access'));
    await tester.pump();
    expect(granted, 1);
  });

  testWidgets('ready state runs the test command and shows diagnostics', (
    tester,
  ) async {
    var runs = 0;
    await _pump(tester, status: _ready, onRunTest: () => runs++);

    expect(
      find.text('Shizuku is running and access is granted.'),
      findsOneWidget,
    );
    expect(find.text('Grant access'), findsNothing);
    await tester.tap(find.text('Run test command'));
    await tester.pump();
    expect(runs, 1);

    await _pump(tester, status: _ready, diagnostics: 'exit 0\nuid=2000(shell)');
    expect(find.text('Diagnostics'), findsOneWidget);
    expect(find.textContaining('uid=2000(shell)'), findsOneWidget);
  });

  testWidgets('loading hides the summary', (tester) async {
    await _pump(tester, status: _ready, loading: true);

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.text('Shizuku is running and access is granted.'),
      findsNothing,
    );
  });
}
