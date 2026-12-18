import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:Kelivo/core/database/app_database.dart';
import 'package:Kelivo/core/database/business_preferences.dart';
import 'package:Kelivo/core/database/business_repository.dart';
import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/models/conversation.dart';
import 'package:Kelivo/core/models/memory_entry.dart';
import 'package:Kelivo/core/providers/assistant_provider.dart';
import 'package:Kelivo/core/providers/instruction_injection_provider.dart';
import 'package:Kelivo/core/providers/mcp_provider.dart';
import 'package:Kelivo/core/providers/memory_provider.dart';
import 'package:Kelivo/core/providers/memory_provider_v2.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';
import 'package:Kelivo/core/providers/user_provider.dart';
import 'package:Kelivo/core/providers/world_book_provider.dart';
import 'package:Kelivo/core/services/chat/chat_service.dart';
import 'package:Kelivo/core/services/mcp/mcp_tool_service.dart';
import 'package:Kelivo/core/services/media/media_generation_runner.dart';
import 'package:Kelivo/core/services/memory/memory_pipeline.dart';
import 'package:Kelivo/core/services/memory/memory_repository.dart';
import 'package:Kelivo/features/agent/services/agent_chat_request.dart';
import 'package:Kelivo/features/agent/services/agent_prompt.dart';
import 'package:Kelivo/features/agent/services/agent_toolset.dart';
import 'package:Kelivo/features/home/services/ask_user_interaction_service.dart';
import 'package:Kelivo/features/home/services/local_tools_service.dart';
import 'package:Kelivo/features/home/services/tool_approval_service.dart';
import 'package:Kelivo/l10n/app_localizations.dart';
import 'package:Kelivo/utils/sandbox_path_resolver.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final Directory root;
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      p.join(root.path, 'Documents');
  @override
  Future<String?> getApplicationSupportPath() async =>
      p.join(root.path, 'Library', 'Application Support');
  @override
  Future<String?> getApplicationCachePath() async =>
      p.join(root.path, 'Library', 'Caches');
  @override
  Future<String?> getTemporaryPath() async => p.join(root.path, 'tmp');
}

void main() {
  testWidgets('voice uses the shared assembler for memory, prompt, and tools', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    late Directory root;
    late PathProviderPlatform previousPaths;

    late AppDatabase database;
    late ChatDatabaseRepository chatRepository;
    late ChatService chat;
    late SettingsProvider settings;
    late AssistantProvider assistants;
    late UserProvider user;
    late McpProvider mcp;
    late McpToolService mcpTools;
    late MemoryRepository memoryRepository;
    late MemoryProviderV2 memoryV2;
    late MemoryPipelineService pipeline;
    late ToolApprovalService approvals;
    late AskUserInteractionService askUser;
    late InstructionInjectionProvider instructions;
    late WorldBookProvider worldBooks;
    late MemoryProvider legacyMemory;
    late String assistantId;
    late Conversation conversation;

    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('agent_chat_request_');
      previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root);
      SandboxPathResolver.debugSetDirs(
        docsDir: p.join(root.path, 'Documents'),
        supportDir: p.join(root.path, 'Library', 'Application Support'),
      );
      database = AppDatabase(
        NativeDatabase.memory(setup: AppDatabase.installSearchFunctions),
      );
      final businessRepository = BusinessRepository(database);
      final preferences = BusinessPreferences(businessRepository);
      await preferences.load();
      chatRepository = ChatDatabaseRepository(database);
      await chatRepository.ensureReady();
      chat = ChatService(existingRepository: chatRepository, safeLaunch: true);
      await chat.init();
      settings = SettingsProvider(preferences);
      await settings.loaded;
      assistants = AssistantProvider(
        preferences: preferences,
        chatService: chat,
      );
      await assistants.loaded;
      user = UserProvider(preferences: preferences);
      mcp = McpProvider(preferences: preferences);
      await mcp.loaded;
      mcpTools = McpToolService();
      memoryRepository = MemoryRepository(preferences);
      memoryV2 = MemoryProviderV2(
        repository: memoryRepository,
        chatRepository: chatRepository,
      );
      pipeline = MemoryPipelineService(
        chatService: chat,
        repository: memoryRepository,
        chatRepository: chatRepository,
        settings: () => settings,
        assistants: () => assistants,
        memoryV2: () => memoryV2,
      );
      approvals = ToolApprovalService();
      askUser = AskUserInteractionService();
      instructions = InstructionInjectionProvider(preferences: preferences);
      worldBooks = WorldBookProvider(preferences: preferences);
      legacyMemory = MemoryProvider(preferences: preferences);

      await memoryRepository.create(
        scope: MemoryScope.global,
        type: MemoryType.identity,
        content: 'Likes blue.',
        source: MemorySource.manual,
      );
      await settings.setProviderConfig(
        'test',
        ProviderConfig(
          id: 'test',
          enabled: true,
          name: 'Test',
          apiKey: 'test-key',
          baseUrl: 'https://example.com/v1',
          models: const ['test-model'],
          modelOverrides: const {
            'test-model': {
              'abilities': ['tool'],
            },
          },
        ),
      );
      assistantId = await assistants.addAssistant(name: 'Voice test');
      final assistant = assistants.getById(assistantId)!;
      await assistants.updateAssistant(
        assistant.copyWith(
          systemPrompt: 'Base assistant prompt.',
          enableMemory: true,
          allowPastConversationRecall: true,
          localToolIds: const [
            LocalToolNames.timeInfo,
            LocalToolNames.askUser,
            LocalToolNames.textToSpeech,
          ],
        ),
      );
      conversation = await chat.createConversation(
        title: 'Voice test',
        assistantId: assistantId,
        activate: false,
      );
      await chat.addMessage(
        conversationId: conversation.id,
        role: 'user',
        content: 'What is my favourite colour?',
      );
    });

    try {
      final contextKey = GlobalKey();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ChatService>.value(value: chat),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<AssistantProvider>.value(value: assistants),
            ChangeNotifierProvider<UserProvider>.value(value: user),
            ChangeNotifierProvider<McpProvider>.value(value: mcp),
            ChangeNotifierProvider<McpToolService>.value(value: mcpTools),
            ChangeNotifierProvider<MemoryProviderV2>.value(value: memoryV2),
            ChangeNotifierProvider<InstructionInjectionProvider>.value(
              value: instructions,
            ),
            ChangeNotifierProvider<WorldBookProvider>.value(value: worldBooks),
            ChangeNotifierProvider<MemoryProvider>.value(value: legacyMemory),
            ChangeNotifierProvider<ToolApprovalService>.value(value: approvals),
            ChangeNotifierProvider<AskUserInteractionService>.value(
              value: askUser,
            ),
            Provider<MemoryPipelineService>.value(value: pipeline),
            Provider<MediaGenerationRunner?>.value(value: null),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: Builder(
                key: contextKey,
                builder: (context) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      final context = contextKey.currentContext!;

      await tester.runAsync(() async {
        final assembler = AgentChatRequestAssembler(
          chatService: chat,
          contextProvider: context,
        );
        try {
          final messages = await chat.loadMessages(conversation.id);
          final prepared = await assembler.prepare(
            messages: messages,
            conversation: conversation,
            settings: settings,
            assistant: assistants.getById(assistantId),
            providerKey: 'test',
            modelId: 'test-model',
            approvalService: approvals,
            askUserService: askUser,
          );
          appendAgentVoicePrompt(
            prepared.apiMessages,
            template: null,
            replyLanguage: 'auto',
          );

          final system = prepared.apiMessages.first;
          expect(system['role'], 'system');
          expect(system['content'], contains('Base assistant prompt.'));
          expect(system['content'], contains('<user_memory'));
          expect(system['content'], contains(agentSystemPrompt));

          final lastUser = prepared.apiMessages.lastWhere(
            (m) => m['role'] == 'user',
          );
          expect(lastUser['content'], contains('Likes blue.'));

          final sharedTools = {
            for (final definition in prepared.toolDefs)
              voiceToolName(definition),
          };
          expect(sharedTools, containsAll(['memory_update', 'get_time_info']));
          expect(
            sharedTools,
            containsAll(['ask_user_input_v0', 'text_to_speech']),
          );
          final voiceTools = {
            for (final definition in voiceToolDefinitions(prepared.toolDefs))
              voiceToolName(definition),
          };
          expect(voiceTools, containsAll(['memory_update', 'get_time_info']));
          expect(voiceTools, isNot(contains('ask_user_input_v0')));
          expect(voiceTools, isNot(contains('text_to_speech')));
          expect(prepared.onToolCall, isNotNull);
        } finally {
          assembler.dispose();
        }
      });
    } finally {
      await tester.runAsync(() async {
        approvals.dispose();
        askUser.dispose();
        instructions.dispose();
        worldBooks.dispose();
        legacyMemory.dispose();
        memoryV2.dispose();
        mcpTools.dispose();
        mcp.dispose();
        assistants.dispose();
        settings.dispose();
        await chat.close();
        await database.close();
        PathProviderPlatform.instance = previousPaths;
        SandboxPathResolver.debugSetDirs(docsDir: null, supportDir: null);
        if (await root.exists()) await root.delete(recursive: true);
      });
    }
  });
}
