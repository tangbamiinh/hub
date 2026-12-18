import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/features/agent/services/agent_turn.dart';
import 'package:Kelivo/features/agent/widgets/agent_bubble.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

Widget _host(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('shows the user transcript and the reply', (tester) async {
    final turn = AgentTurn(id: '1', user: 'What is a hash table?')
      ..reply = 'It maps keys to buckets.';
    await tester.pumpWidget(_host(AgentBubble(turn: turn)));
    expect(find.text('What is a hash table?'), findsOneWidget);
    expect(find.text('It maps keys to buckets.'), findsOneWidget);
  });

  testWidgets('hides the transcript when showUser is false', (tester) async {
    final turn = AgentTurn(id: '2', user: 'secret')..reply = 'ok';
    await tester.pumpWidget(_host(AgentBubble(turn: turn, showUser: false)));
    expect(find.text('secret'), findsNothing);
    expect(find.text('ok'), findsOneWidget);
  });

  testWidgets('shows a thinking row while the reply is empty', (tester) async {
    final turn = AgentTurn(id: '3', user: 'Hello');
    await tester.pumpWidget(_host(AgentBubble(turn: turn)));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Thinking…'), findsOneWidget);
  });

  testWidgets('shows the failure reason on a failed turn', (tester) async {
    final turn = AgentTurn(id: '4', user: 'Hello')..error = 'No network';
    await tester.pumpWidget(_host(AgentBubble(turn: turn)));
    expect(find.text('No network'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
