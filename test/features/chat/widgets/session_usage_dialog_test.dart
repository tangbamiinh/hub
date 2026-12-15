import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:Kelivo/core/database/usage_ledger_repository.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/services/usage/usage_recorder.dart';
import 'package:Kelivo/core/utils/model_cost.dart';
import 'package:Kelivo/features/chat/widgets/session_usage_dialog.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

import '../../../support/business_test_harness.dart';

ConversationUsageTotals _totals({
  int requests = 2,
  int input = 1500,
  int output = 150,
  int cacheRead = 300,
  int costMicros = 700000,
}) => ConversationUsageTotals(
  requests: requests,
  estimatedRequests: 0,
  inputTokens: input,
  outputTokens: output,
  cacheReadTokens: cacheRead,
  cacheWriteTokens: 0,
  reasoningTokens: 0,
  costMicros: costMicros,
  partial: false,
);

class _FakeLedger extends Fake implements UsageLedgerRepository {
  _FakeLedger(this.totals);

  ConversationUsageTotals totals;
  int reads = 0;

  @override
  Future<void> priceBackfillOnce(UsagePriceLookup priceOf) async {}

  @override
  Future<ConversationUsageTotals> conversationUsage(
    String conversationId,
    UsageCurrency currency,
  ) async {
    reads++;
    return totals;
  }
}

class _Chat extends ChatService {
  _Chat(this.ledger);

  final _FakeLedger ledger;

  @override
  Future<UsageLedgerRepository> usageLedger() async => ledger;
}

Future<void> _pump(
  WidgetTester tester, {
  required SettingsProvider settings,
  required ChatService chat,
}) => tester.pumpWidget(
  MultiProvider(
    providers: [
      ChangeNotifierProvider<SettingsProvider>.value(value: settings),
      ChangeNotifierProvider<ChatService>.value(value: chat),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(
        body: Center(child: SessionUsageButton(conversationId: 'c1')),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the metadata button opens the session totals and stays live', (
    tester,
  ) async {
    final settings = SettingsProvider(createBusinessTestPreferences());
    await settings.loaded;
    final ledger = _FakeLedger(_totals());
    await _pump(tester, settings: settings, chat: _Chat(ledger));

    await tester.tap(find.byType(SessionUsageButton));
    await tester.pumpAndSettle();

    expect(find.byType(SessionUsageDialog), findsOneWidget);
    expect(find.text('1,650'), findsOneWidget);
    expect(find.text('1,500'), findsOneWidget);
    expect(find.text('150'), findsOneWidget);
    expect(find.text('300'), findsOneWidget);
    // Conversation cost stays opt-in, like the per-message details.
    expect(find.text(r'$0.7'), findsNothing);

    ledger.totals = _totals(requests: 3, input: 2500, output: 250);
    UsageRecorder.instance.revision.value++;
    await tester.pumpAndSettle();
    expect(find.text('2,750'), findsOneWidget);
    expect(ledger.reads, greaterThanOrEqualTo(2));

    await settings.setShowConversationCost(true);
    await tester.pumpAndSettle();
    expect(find.text(r'$0.7'), findsOneWidget);
  });
}
