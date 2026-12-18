import 'dart:convert';

import '../../../core/services/api/chat_api_helpers.dart';
import '../../home/services/local_tools_service.dart';

/// Tools that do not fit a spoken session without a voice-specific interaction
/// surface. They stay configured on the assistant, but the voice loop does not
/// advertise them and returns a tool error if a model hallucinates one.
const Set<String> voiceExcludedTools = {
  LocalToolNames.askUser,
  LocalToolNames.textToSpeech,
};

String? voiceToolName(Map<String, dynamic> definition) {
  final function = definition['function'];
  if (function is Map) {
    final name = function['name'];
    if (name is String && name.trim().isNotEmpty) return name.trim();
  }
  final name = definition['name'];
  return name is String && name.trim().isNotEmpty ? name.trim() : null;
}

/// Keeps the assistant's tool set, minus tools that need a voice-specific
/// interaction. The shared text-chat handler still executes everything else.
List<Map<String, dynamic>> voiceToolDefinitions(
  List<Map<String, dynamic>> definitions,
) => [
  for (final definition in definitions)
    if (!voiceExcludedTools.contains(voiceToolName(definition))) definition,
];

/// Wraps the shared handler so a filtered tool can never execute even if the
/// model invents a call for it.
ToolCallHandler? wrapVoiceToolHandler(ToolCallHandler? handler) {
  if (handler == null) return null;
  return (name, args, {toolCallId}) {
    if (voiceExcludedTools.contains(name)) {
      return Future.value(
        jsonEncode(<String, dynamic>{
          'type': 'tool_error',
          'error': 'tool_disabled',
          'message': 'This tool is not available in spoken mode.',
          'tool': name,
          'instruction':
              'Do not call this tool in voice mode. Answer using speech instead.',
        }),
      );
    }
    return handler(name, args, toolCallId: toolCallId);
  };
}
