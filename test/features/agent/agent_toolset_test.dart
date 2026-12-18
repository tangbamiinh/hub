import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/utils/mcp_structured_image.dart';
import 'package:Kelivo/features/agent/services/agent_toolset.dart';

Map<String, dynamic> _def(String name) => {
  'type': 'function',
  'function': {'name': name},
};

void main() {
  test('filters voice-incompatible tools and keeps the rest', () {
    final defs = voiceToolDefinitions([
      _def('get_time_info'),
      _def('ask_user_input_v0'),
      _def('text_to_speech'),
      _def('memory_update'),
    ]);
    expect(defs.map(voiceToolName), ['get_time_info', 'memory_update']);
  });

  test(
    'wrapped handler rejects filtered tools without calling shared one',
    () async {
      var called = false;
      Future<String> handler(
        String name,
        Map<String, dynamic> args, {
        String? toolCallId,
      }) async {
        called = true;
        return 'ok';
      }

      final wrapped = wrapVoiceToolHandler(handler)!;
      final result = ClientToolResult.fromHandler(
        await wrapped('text_to_speech', {'text': 'hi'}),
      );
      expect(called, isFalse);
      final decoded = jsonDecode(result.content) as Map<String, dynamic>;
      expect(decoded['error'], 'tool_disabled');
      expect(decoded['tool'], 'text_to_speech');
    },
  );

  test('wrapped handler forwards allowed tools', () async {
    Future<String> handler(
      String name,
      Map<String, dynamic> args, {
      String? toolCallId,
    }) async => 'called:$name';
    final wrapped = wrapVoiceToolHandler(handler)!;
    final result = ClientToolResult.fromHandler(
      await wrapped('get_time_info', const {}),
    );
    expect(result.content, 'called:get_time_info');
  });
}
