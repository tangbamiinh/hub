import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant.dart';
import '../../../core/models/chat_message.dart';
import '../../../core/models/conversation.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../home/controllers/chat_controller.dart';
import '../../home/controllers/generation_controller.dart';
import '../../home/controllers/stream_controller.dart' as home_stream;
import '../../home/services/ask_user_interaction_service.dart';
import '../../home/services/message_builder_service.dart';
import '../../home/services/message_generation_service.dart';
import '../../home/services/tool_approval_service.dart';

/// Voice-side entry point into the same text-chat request assembly used by a
/// normal conversation.
///
/// The prompt, memory snapshot/rules, tool definitions, MCP route snapshot,
/// workspace context and tool handler all come from [MessageGenerationService]
/// rather than a voice-only copy. A normal chat keeps its own instance of the
/// same service stack.
class AgentChatRequestAssembler {
  AgentChatRequestAssembler({
    required this.chatService,
    required this.contextProvider,
  }) {
    _messageBuilder = MessageBuilderService(
      chatService: chatService,
      contextProvider: contextProvider,
    );
    _streamController = home_stream.StreamController(
      onStateChanged: () {},
      getSettingsProvider: () => contextProvider.read<SettingsProvider>(),
      getCurrentConversationId: () => null,
    );
    _chatController = ChatController(chatService: chatService);
    _generationController = GenerationController(
      chatService: chatService,
      chatController: _chatController,
      streamController: _streamController,
      messageBuilderService: _messageBuilder,
      contextProvider: contextProvider,
      onStateChanged: () {},
      getTitleForLocale: (_) => '',
    );
    _messageGeneration = MessageGenerationService(
      chatService: chatService,
      messageBuilderService: _messageBuilder,
      generationController: _generationController,
      streamController: _streamController,
      contextProvider: contextProvider,
    );
  }

  final ChatService chatService;
  final BuildContext contextProvider;

  late final MessageBuilderService _messageBuilder;
  late final home_stream.StreamController _streamController;
  late final ChatController _chatController;
  late final GenerationController _generationController;
  late final MessageGenerationService _messageGeneration;

  Future<PreparedGeneration> prepare({
    required List<ChatMessage> messages,
    required Conversation conversation,
    required SettingsProvider settings,
    required Assistant? assistant,
    required String providerKey,
    required String modelId,
    ToolApprovalService? approvalService,
    AskUserInteractionService? askUserService,
  }) {
    return _messageGeneration.prepareApiMessagesWithInjections(
      messages: messages,
      versionSelections: chatService.getVersionSelections(conversation.id),
      currentConversation: conversation.copyWith(truncateIndex: -1),
      settings: settings,
      assistant: assistant,
      assistantId: assistant?.id,
      providerKey: providerKey,
      modelId: modelId,
      approvalService: approvalService,
      askUserService: askUserService,
    );
  }

  void dispose() {
    _chatController.dispose();
  }
}
