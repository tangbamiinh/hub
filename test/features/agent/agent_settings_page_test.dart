import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:Kelivo/features/agent/pages/agent_settings_page.dart';
import 'package:Kelivo/features/agent/services/agent_settings.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

Future<Map<String, dynamic>> _stored(WidgetTester tester) async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(AgentSettings.storageKey);
  expect(raw, isNotNull);
  return jsonDecode(raw!) as Map<String, dynamic>;
}

Future<void> _pumpPage(
  WidgetTester tester,
  AgentSettings settings, {
  ValueChanged<AgentSettings?>? onResult,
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
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                final result = await Navigator.of(context).push(
                  MaterialPageRoute<AgentSettings>(
                    builder: (_) =>
                        AgentSettingsPage(settings: settings, asrService: null),
                  ),
                );
                onResult?.call(result);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows the current values', (tester) async {
    await _pumpPage(tester, AgentSettings());
    expect(find.text('Voice agent settings'), findsOneWidget);
    expect(find.text('Speak replies'), findsOneWidget);
    expect(find.text('Show what you said'), findsOneWidget);
    expect(find.text('Current app model'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(
      find.text('English · Vietnamese · Simplified Chinese'),
      findsOneWidget,
    );
    expect(find.text('220 tokens'), findsOneWidget);
    expect(find.text('15 seconds'), findsOneWidget);
  });

  testWidgets('switches save immediately', (tester) async {
    await _pumpPage(tester, AgentSettings());
    await tester.tap(find.text('Speak replies'));
    await tester.pumpAndSettle();
    expect((await _stored(tester))['speakReplies'], isFalse);

    await tester.tap(find.text('Show what you said'));
    await tester.pumpAndSettle();
    expect((await _stored(tester))['showTranscript'], isFalse);
  });

  testWidgets('picks a reply language and a token limit', (tester) async {
    await _pumpPage(tester, AgentSettings());

    await tester.tap(find.text('Reply language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vietnamese'));
    await tester.pumpAndSettle();
    expect(find.text('Vietnamese'), findsOneWidget);
    expect((await _stored(tester))['replyLanguage'], 'vi');

    await tester.tap(find.text('Longest reply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('400 tokens'));
    await tester.pumpAndSettle();
    expect(find.text('400 tokens'), findsOneWidget);
    expect((await _stored(tester))['maxReplyTokens'], 400);
  });

  testWidgets('edits and resets the system prompt', (tester) async {
    await _pumpPage(tester, AgentSettings());

    await tester.tap(find.text('System prompt'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Be very brief.');
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('OK')),
    );
    await tester.pumpAndSettle();
    expect((await _stored(tester))['systemPrompt'], 'Be very brief.');

    await tester.tap(find.text('System prompt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset to default'));
    await tester.pumpAndSettle();
    expect((await _stored(tester))['systemPrompt'], isNull);
  });

  testWidgets('OK returns the edited settings', (tester) async {
    AgentSettings? result;
    await _pumpPage(
      tester,
      AgentSettings(),
      onResult: (value) => result = value,
    );
    await tester.tap(find.text('Speak replies'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.speakReplies, isFalse);
    expect(result!.languages, ['en', 'vi', 'zh']);
  });
}
