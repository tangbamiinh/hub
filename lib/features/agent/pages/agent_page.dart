import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/models/assistant.dart';
import '../../../core/models/conversation.dart';
import '../../../core/models/reasoning_request.dart';
import '../../../core/models/usage_event.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/tts_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/api/stream/stream_chunk.dart';
import '../../../core/services/api/stream/stream_chunk_handler.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../core/services/memory/memory_pipeline.dart';
import '../../../core/services/screen_wakelock.dart';
import '../../../icons/lucide_adapter.dart' as lucide;
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../services/agent_chat_request.dart';
import '../services/agent_engine.dart';
import '../services/agent_prompt.dart';
import '../services/agent_session.dart';
import '../services/agent_settings.dart';
import '../services/agent_toolset.dart';
import '../widgets/agent_bubble.dart';
import '../../home/services/ask_user_interaction_service.dart';
import '../../home/services/tool_approval_service.dart';
import '../../home/utils/model_display_helper.dart';
import '../../interpreter/services/interpreter_asr.dart';
import '../../interpreter/services/interpreter_audio_route.dart';
import 'agent_settings_page.dart';

/// Personal voice agent: speak, get a spoken answer.
///
/// The pipeline is mic -> energy VAD -> ASR -> Umans stream -> sentence
/// chunker -> TTS. The interpreter's capture and segmentation state machine is
/// reused through [AgentEngine]; the interpreter lane itself stays untouched.
class AgentPage extends StatefulWidget {
  const AgentPage({super.key});

  @override
  State<AgentPage> createState() => _AgentPageState();
}

class _AgentPageState extends State<AgentPage> {
  AgentSettings _settings = AgentSettings();
  AgentEngine? _engine;
  InterpreterMicrophone? _microphone;
  InterpreterRecognizer? _recognizer;
  String? _defaultProviderKey;
  String? _defaultModelId;
  String? _providerKey;
  String? _modelId;
  String? _setupError;
  String? _requestId;
  String? _activeConversationId;
  String? _toolStatus;
  AgentChatRequestAssembler? _requestAssembler;
  List<AgentTurn> _restoredTurns = const [];
  bool _restoredTurnsApplied = false;
  bool _starting = false;
  InterpreterAudioSnapshot _audio = const InterpreterAudioSnapshot.empty();
  final ScrollController _scroll = ScrollController();
  int _lastTurnCount = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSettings());
    final settings = context.read<SettingsProvider>();
    final assistant = context.read<AssistantProvider>().currentAssistant;
    _defaultProviderKey =
        assistant?.chatModelProvider ?? settings.currentModelProvider;
    _defaultModelId = assistant?.chatModelId ?? settings.currentModelId;
    _providerKey = _defaultProviderKey;
    _modelId = _defaultModelId;
  }

  @override
  void dispose() {
    _cancelPendingInteractions(_activeConversationId);
    _requestAssembler?.dispose();
    _requestAssembler = null;
    final engine = _engine;
    _engine = null;
    if (engine != null) {
      if (engine.isRunning) ScreenWakelock.release();
      unawaited(engine.stop());
      engine.dispose();
    }
    final microphone = _microphone;
    if (microphone != null) unawaited(microphone.dispose());
    final recognizer = _recognizer;
    final closeRecognizer = recognizer?.dispose;
    if (closeRecognizer != null) unawaited(closeRecognizer());
    final id = _requestId;
    if (id != null) ChatApiService.cancelRequest(id);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final settings = await AgentSettings.load();
    final audio = await InterpreterAudioRoute.list();
    final savedConversation = await _loadSavedConversation(
      settings.conversationId,
    );
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _audio = audio;
      _providerKey = settings.providerKey ?? _defaultProviderKey;
      _modelId = settings.modelId ?? _defaultModelId;
      _activeConversationId = savedConversation?.id;
      _restoredTurns = savedConversation?.turns ?? const [];
    });
    final engine = _engine;
    if (engine != null && !_restoredTurnsApplied) {
      engine.restoreTurns(_restoredTurns);
      _restoredTurnsApplied = true;
      _lastTurnCount = _restoredTurns.length;
    }
  }

  Future<({String id, List<AgentTurn> turns})?> _loadSavedConversation(
    String? conversationId,
  ) async {
    if (conversationId == null || conversationId.trim().isEmpty) return null;
    try {
      final chat = context.read<ChatService>();
      await chat.init();
      final conversation = chat.getConversation(conversationId);
      if (conversation == null) return null;
      final messages = await chat.loadMessages(conversationId);
      return (id: conversationId, turns: agentTurnsFromMessages(messages));
    } catch (_) {
      return null;
    }
  }

  Future<void> _start() async {
    if (_starting) return;
    final l10n = AppLocalizations.of(context)!;
    final settings = context.read<SettingsProvider>();
    final service = settings.selectedAsrService;
    if (service == null) {
      setState(() => _setupError = l10n.agentPageNeedsSpeechService);
      return;
    }
    if (_providerKey == null || _modelId == null) {
      setState(() => _setupError = l10n.agentPageNoModel);
      return;
    }
    setState(() {
      _starting = true;
      _setupError = null;
    });
    try {
      await _applyAudioRoute();
      _recognizer ??= InterpreterRecognizer.from(
        service,
        pool: _settings.languages,
      );
      _microphone ??= InterpreterMicrophone();
      final engine = _engine ??= _buildEngine();
      await engine.start();
      if (engine.isRunning) ScreenWakelock.acquire();
      if (!mounted) return;
      if (engine.error != null) setState(() => _setupError = engine.error);
    } catch (e) {
      if (mounted) setState(() => _setupError = '$e');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  bool get _outputIsHeadset =>
      _audio.output(_settings.outputDeviceId)?.isHeadset ?? false;

  /// Puts the session on the chosen communication route, the same route the
  /// interpreter uses, so replies play as VOICE_COMMUNICATION.
  Future<void> _applyAudioRoute() async {
    final audio = await InterpreterAudioRoute.list();
    if (!mounted) return;
    setState(() => _audio = audio);
    final applied = await InterpreterAudioRoute.select(
      inputId: _settings.inputDeviceId,
      outputId: _settings.outputDeviceId,
    );
    if (!applied &&
        (_settings.inputDeviceId != null || _settings.outputDeviceId != null)) {
      // The chosen device went away before the session started.
      await InterpreterAudioRoute.clear();
    }
    if (!mounted) return;
    final output = _audio.output(_settings.outputDeviceId);
    context.read<TtsProvider>().setPlaybackContext(
      AudioContext(
        android: AudioContextAndroid(
          isSpeakerphoneOn:
              output != null && !output.isHeadset && output.type == 'Speaker',
          audioMode: AndroidAudioMode.inCommunication,
          contentType: AndroidContentType.speech,
          usageType: AndroidUsageType.voiceCommunication,
          audioFocus: AndroidAudioFocus.gain,
        ),
      ),
    );
  }

  Future<void> _releaseAudioRoute() async {
    context.read<TtsProvider>().setPlaybackContext(null);
    await InterpreterAudioRoute.clear();
  }

  AgentEngine _buildEngine() {
    final engine =
        AgentEngine(
            sampleRate: _recognizer?.sampleRate ?? 16000,
            openMicrophone: _openMicrophone,
            closeMicrophone: _closeMicrophone,
            recognize: _recognize,
            respond: _respond,
            speak: _speak,
            maxUtterance: Duration(seconds: _settings.maxUtteranceSeconds),
            // A headset physically breaks the loop between the speaker and the
            // microphone, so there is nothing to wait out after a reply.
            echoTail: _outputIsHeadset
                ? Duration.zero
                : const Duration(milliseconds: 450),
          )
          ..addListener(_onEngineChanged)
          ..speakReplies = _settings.speakReplies;
    if (!_restoredTurnsApplied) {
      engine.restoreTurns(_restoredTurns);
      _restoredTurnsApplied = true;
      _lastTurnCount = _restoredTurns.length;
    }
    return engine;
  }

  Future<Stream<Uint8List>> _openMicrophone() {
    final recognizer = _recognizer;
    final microphone = _microphone;
    if (recognizer == null || microphone == null) {
      throw StateError('no recognizer');
    }
    return microphone.open(recognizer.sampleRate);
  }

  Future<void> _closeMicrophone() async {
    final microphone = _microphone;
    if (microphone != null) await microphone.close();
  }

  Future<String> _recognize(Uint8List pcm16) async {
    final recognizer = _recognizer;
    if (recognizer == null) throw StateError('no recognizer');
    return recognizer.transcribe(pcm16);
  }

  Future<void> _speak(String text) {
    return context.read<TtsProvider>().speak(text, plainText: true);
  }

  void _onEngineChanged() {
    if (!mounted) return;
    setState(() {});
    final engine = _engine;
    if (engine == null) return;
    if (engine.turns.length != _lastTurnCount) {
      _lastTurnCount = engine.turns.length;
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  static const Duration _replyTimeout = Duration(seconds: 30);
  static const Duration _toolReplyTimeout = Duration(seconds: 120);
  static const Duration _longToolReplyTimeout = Duration(minutes: 5);
  static const int _voiceHistoryMessages = 20;
  static const int _voiceToolMaxTokens = 400;

  Stream<String> _respond(List<AgentTurn> history, String text) async* {
    if (!mounted) throw StateError('unmounted');
    final settings = context.read<SettingsProvider>();
    final assistants = context.read<AssistantProvider>();
    await assistants.loaded;
    if (!mounted) throw StateError('unmounted');
    final chat = context.read<ChatService>();
    await chat.init();
    if (!mounted) throw StateError('unmounted');
    final session = await _ensureConversation();
    if (!mounted) throw StateError('unmounted');
    final conversation = session.conversation;
    final assistant = session.assistant;
    final model = _resolveVoiceModel(settings, assistant, conversation);
    final providerKey = model.providerKey;
    final modelId = model.modelId;
    if (providerKey == null || modelId == null) {
      throw StateError('no chat model');
    }
    final assembler = _requestAssembler ??= AgentChatRequestAssembler(
      chatService: chat,
      contextProvider: context,
    );
    final userMessage = await chat.addMessage(
      conversationId: conversation.id,
      role: 'user',
      content: text,
    );
    final allMessages = await chat.loadMessages(conversation.id);
    final messages = allMessages.length > _voiceHistoryMessages
        ? allMessages.sublist(allMessages.length - _voiceHistoryMessages)
        : allMessages;
    if (!mounted) throw StateError('unmounted');
    ToolApprovalService? approvals;
    AskUserInteractionService? askUsers;
    try {
      approvals = context.read<ToolApprovalService>();
    } catch (_) {}
    try {
      askUsers = context.read<AskUserInteractionService>();
    } catch (_) {}
    final prepared = await assembler.prepare(
      messages: messages,
      conversation: conversation,
      settings: settings,
      assistant: assistant,
      providerKey: providerKey,
      modelId: modelId,
      approvalService: approvals,
      askUserService: askUsers,
    );
    appendAgentVoicePrompt(
      prepared.apiMessages,
      template: _settings.systemPrompt,
      replyLanguage: _settings.replyLanguage,
    );
    final toolDefinitions = voiceToolDefinitions(prepared.toolDefs);
    final toolHandler = toolDefinitions.isEmpty
        ? null
        : wrapVoiceToolHandler(prepared.onToolCall);
    final useTools = toolDefinitions.isNotEmpty && toolHandler != null;
    final requestId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
    _requestId = requestId;
    if (mounted) setState(() => _toolStatus = null);
    final chunkHandler = StreamChunkHandler();
    var assistantSaved = false;
    final streamedText = StringBuffer();
    try {
      final stream = ChatApiService.sendMessageStream(
        attribution: UsageAttribution(
          UsagePurpose.chat,
          conversationId: conversation.id,
          assistantId: assistant?.id,
        ),
        config: settings.getProviderConfig(providerKey),
        modelId: modelId,
        messages: prepared.apiMessages,
        tools: useTools ? toolDefinitions : null,
        onToolCall: useTools ? toolHandler : null,
        // Voice turns must not wait for a reasoning pass before the first token.
        reasoning: ReasoningRequest.off,
        temperature: 0.4,
        // Tool arguments may need more room than the final spoken reply.
        maxTokens: useTools && _settings.maxReplyTokens < _voiceToolMaxTokens
            ? _voiceToolMaxTokens
            : _settings.maxReplyTokens,
        requestTimeout: useTools
            ? (voiceToolsetHasLongRunningTools(toolDefinitions)
                  ? _longToolReplyTimeout
                  : _toolReplyTimeout)
            : _replyTimeout,
        requestId: requestId,
        conversationId: conversation.id,
        textOnly: false,
        parseMarkdownImageLinks: false,
      );
      await for (final chunk in stream) {
        chunkHandler.handle(chunk);
        if (chunk is ToolCallStart && chunk.toolName.isNotEmpty) {
          _setToolStatus(chunk.toolName);
        } else if (chunk is TextDelta && chunk.text.isNotEmpty) {
          if (_toolStatus != null) _setToolStatus(null);
          streamedText.write(chunk.text);
          yield chunk.text;
        }
      }
      if (streamedText.toString().trim().isNotEmpty) {
        final result = chunkHandler.toResult();
        await chat.addMessage(
          conversationId: conversation.id,
          role: 'assistant',
          parts: result.parts,
          modelId: modelId,
          providerId: providerKey,
          totalTokens: result.totalUsage?.totalTokens,
        );
        assistantSaved = true;
        _scheduleMemoryExtraction(
          chat: chat,
          assistant: assistant,
          conversationId: conversation.id,
        );
      }
    } finally {
      if (!assistantSaved) {
        final partial = streamedText.toString().trim();
        if (partial.isNotEmpty) {
          try {
            await chat.addMessage(
              conversationId: conversation.id,
              role: 'assistant',
              content: partial,
              modelId: modelId,
              providerId: providerKey,
            );
            assistantSaved = true;
          } catch (_) {}
        }
        if (!assistantSaved) {
          try {
            await chat.deleteMessage(userMessage.id);
          } catch (_) {}
        }
      }
      if (_requestId == requestId) _requestId = null;
      if (mounted && _toolStatus != null) setState(() => _toolStatus = null);
    }
  }

  Future<({Conversation conversation, Assistant? assistant})>
  _ensureConversation() async {
    final l10n = AppLocalizations.of(context)!;
    final chat = context.read<ChatService>();
    final assistants = context.read<AssistantProvider>();
    await chat.init();
    await assistants.loaded;
    Conversation? conversation;
    Assistant? assistant;
    final candidateId = _activeConversationId ?? _settings.conversationId;
    if (candidateId != null && candidateId.trim().isNotEmpty) {
      conversation = chat.getConversation(candidateId);
      if (conversation != null) {
        assistant = assistants.resolveConversationAssistant(
          conversation.assistantId,
        );
      }
    }
    if (conversation == null) {
      assistant = assistants.currentAssistant;
      conversation = await chat.createConversation(
        title: l10n.agentPageTitle,
        assistantId: assistant?.id,
        activate: false,
      );
      _activeConversationId = conversation.id;
      _settings.conversationId = conversation.id;
      await _settings.save();
    } else {
      _activeConversationId = conversation.id;
    }
    return (conversation: conversation, assistant: assistant);
  }

  ({String? providerKey, String? modelId}) _resolveVoiceModel(
    SettingsProvider settings,
    Assistant? assistant,
    Conversation conversation,
  ) {
    if (_settings.providerKey != null && _settings.modelId != null) {
      return (providerKey: _settings.providerKey, modelId: _settings.modelId);
    }
    final inherited = resolveChatModel(
      settings,
      assistant: assistant,
      conversation: conversation,
    );
    return (
      providerKey: inherited.providerKey ?? _providerKey,
      modelId: inherited.modelId ?? _modelId,
    );
  }

  void _scheduleMemoryExtraction({
    required ChatService chat,
    required Assistant? assistant,
    required String conversationId,
  }) {
    if (!mounted ||
        assistant == null ||
        !assistant.enableMemory ||
        !assistant.autoOrganizeMemory ||
        chat.isTemporaryConversation(conversationId)) {
      return;
    }
    try {
      context.read<MemoryPipelineService>().scheduleIfNeeded(
        conversationId: conversationId,
        assistantId: assistant.id,
        onError: (error) => debugPrint('Voice memory extraction: $error'),
      );
    } catch (error) {
      debugPrint('Voice memory extraction: $error');
    }
  }

  void _setToolStatus(String? status) {
    if (!mounted) return;
    final next = status == null || status.isEmpty ? null : status;
    if (_toolStatus == next) return;
    setState(() => _toolStatus = next);
  }

  void _cancelPendingInteractions(String? conversationId) {
    if (conversationId == null || conversationId.trim().isEmpty) return;
    try {
      context.read<ToolApprovalService>().cancelForConversation(conversationId);
    } catch (_) {}
    try {
      context.read<AskUserInteractionService>().cancelForConversation(
        conversationId,
      );
    } catch (_) {}
  }

  /// Stops the reply in flight, drops the pending sentences and goes back to
  /// listening. Tapping is the only interrupt: v1 is half-duplex, with no AEC.
  Future<void> _interrupt() async {
    final engine = _engine;
    if (engine == null) return;
    final tts = context.read<TtsProvider>();
    engine.interrupt();
    _cancelPendingInteractions(_activeConversationId);
    final id = _requestId;
    if (id != null) ChatApiService.cancelRequest(id);
    await tts.stop();
    _setToolStatus(null);
    HapticFeedback.lightImpact();
  }

  Future<void> _stopSession() async {
    final engine = _engine;
    if (engine == null || !engine.isRunning) return;
    final tts = context.read<TtsProvider>();
    await engine.stop();
    await _releaseAudioRoute();
    ScreenWakelock.release();
    _cancelPendingInteractions(_activeConversationId);
    final id = _requestId;
    if (id != null) ChatApiService.cancelRequest(id);
    await tts.stop();
    _setToolStatus(null);
  }

  Future<void> _toggle() async {
    final engine = _engine;
    if (engine != null && engine.isRunning) {
      if (engine.phase == AgentPhase.thinking ||
          engine.phase == AgentPhase.speaking) {
        await _interrupt();
      } else {
        await _stopSession();
      }
      if (mounted) setState(() {});
      return;
    }
    await _start();
    HapticFeedback.lightImpact();
  }

  /// Ends the current conversation: stop any turn in flight, stop the voice,
  /// and clear the bubbles so the next utterance starts fresh.
  Future<void> _newSession() async {
    final tts = context.read<TtsProvider>();
    await _stopSession();
    await tts.stop();
    _cancelPendingInteractions(_activeConversationId);
    _engine?.clear();
    _settings.conversationId = null;
    await _settings.save();
    _activeConversationId = null;
    _restoredTurns = const [];
    _restoredTurnsApplied = true;
    _lastTurnCount = 0;
    if (mounted) {
      setState(() {
        _setupError = null;
        _toolStatus = null;
      });
    }
  }

  Future<void> _openSettings() async {
    await _stopSession();
    if (!mounted) return;
    final oldLanguages = List<String>.of(_settings.languages);
    await Navigator.of(context).push<AgentSettings>(
      MaterialPageRoute(
        builder: (_) => AgentSettingsPage(
          settings: _settings,
          asrService: context.read<SettingsProvider>().selectedAsrService,
        ),
      ),
    );
    if (!mounted) return;
    // Read storage instead of trusting the route result: the settings screen
    // saves on every change, and the system back gesture returns nothing.
    final saved = await AgentSettings.load();
    final audio = await InterpreterAudioRoute.list();
    if (!mounted) return;
    setState(() {
      _settings = saved;
      _audio = audio;
      _providerKey = saved.providerKey ?? _defaultProviderKey;
      _modelId = saved.modelId ?? _defaultModelId;
      _setupError = null;
      _engine
        ?..speakReplies = saved.speakReplies
        ..maxUtterance = Duration(seconds: saved.maxUtteranceSeconds)
        ..echoTail = _outputIsHeadset
            ? Duration.zero
            : const Duration(milliseconds: 450);
      if (!listEquals(oldLanguages, saved.languages)) {
        final old = _recognizer;
        _recognizer = null;
        final closeRecognizer = old?.dispose;
        if (closeRecognizer != null) unawaited(closeRecognizer());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final engine = _engine;
    final turns = engine?.turns ?? _restoredTurns;
    final running = engine?.isRunning ?? false;
    final phase = engine?.phase ?? AgentPhase.idle;
    final errorText = _setupError ?? _engineError(engine);
    final status = _statusText(l10n, engine, phase);
    final statusLine = phase == AgentPhase.thinking && _toolStatus != null
        ? '${status.isEmpty ? l10n.agentPageThinking : status} · $_toolStatus'
        : status;
    final approvals = context.watch<ToolApprovalService?>();
    final pendingApprovals = _activeConversationId == null
        ? const <ToolApprovalRequest>[]
        : approvals?.pendingRequests
                  .where(
                    (request) =>
                        request.conversationId == null ||
                        request.conversationId == _activeConversationId,
                  )
                  .toList() ??
              const <ToolApprovalRequest>[];
    final micTooltip = running
        ? (phase == AgentPhase.thinking || phase == AgentPhase.speaking
              ? l10n.agentPageInterrupt
              : l10n.agentPageStop)
        : l10n.agentPageStart;
    return Scaffold(
      appBar: AppBar(
        leading: Tooltip(
          message: l10n.settingsPageBackButton,
          child: IosIconButton(
            icon: lucide.Lucide.ArrowLeft,
            color: cs.onSurface,
            size: 22,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(l10n.agentPageTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: IosIconButton(
              icon: lucide.Lucide.SlidersHorizontal,
              size: 20,
              padding: const EdgeInsets.all(8),
              tooltip: l10n.agentSettingsTitle,
              enabled: !_starting,
              onTap: _openSettings,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: IosIconButton(
              icon: lucide.Lucide.SquarePen,
              size: 20,
              padding: const EdgeInsets.all(8),
              tooltip: l10n.agentPageNewSession,
              enabled: turns.isNotEmpty && !_starting,
              onTap: _newSession,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: turns.isEmpty
                  ? _EmptyState(hint: l10n.agentPageEmptyHint)
                  : ListView.separated(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      itemCount: turns.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (_, index) => AgentBubble(
                        turn: turns[index],
                        showUser: _settings.showTranscript,
                      ),
                    ),
            ),
            if (errorText != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: _Notice(text: errorText),
              ),
            if (statusLine.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                child: Text(
                  statusLine,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: cs.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
            if (pendingApprovals.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                child: _ApprovalNotice(
                  request: pendingApprovals.first,
                  onApprove: () {
                    context.read<ToolApprovalService?>()?.approve(
                      pendingApprovals.first.toolCallId,
                      conversationId: pendingApprovals.first.conversationId,
                    );
                  },
                  onDeny: () {
                    context.read<ToolApprovalService?>()?.deny(
                      pendingApprovals.first.toolCallId,
                      conversationId: pendingApprovals.first.conversationId,
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              child: _MicButton(
                level: engine?.level ?? 0,
                running: running,
                busy: _starting,
                tooltip: micTooltip,
                onTap: _toggle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _engineError(AgentEngine? engine) {
    final error = engine?.error;
    return error == null || error.isEmpty ? null : error;
  }

  String _statusText(
    AppLocalizations l10n,
    AgentEngine? engine,
    AgentPhase phase,
  ) {
    if (engine?.error != null && engine!.error!.isNotEmpty) return '';
    return switch (phase) {
      AgentPhase.listening => l10n.agentPageListening,
      AgentPhase.thinking => l10n.agentPageThinking,
      AgentPhase.speaking => l10n.agentPageSpeaking,
      AgentPhase.failed => '',
      AgentPhase.idle => '',
    };
  }
}

class _ApprovalNotice extends StatelessWidget {
  const _ApprovalNotice({
    required this.request,
    required this.onApprove,
    required this.onDeny,
  });

  final ToolApprovalRequest request;
  final VoidCallback onApprove;
  final VoidCallback onDeny;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final args = request.arguments.isEmpty ? '' : jsonEncode(request.arguments);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.toolApprovalPending,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurface.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            request.toolName,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          if (args.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                args,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurface.withValues(alpha: 0.65),
                ),
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: onDeny, child: Text(l10n.toolApprovalDeny)),
              const SizedBox(width: 4),
              FilledButton(
                onPressed: onApprove,
                child: Text(l10n.workspaceToolApprove),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.hint});

  final String hint;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              lucide.Lucide.Bot,
              size: 40,
              color: cs.onSurface.withValues(alpha: 0.25),
            ),
            const SizedBox(height: 14),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.45,
                color: cs.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          height: 1.35,
          color: cs.onErrorContainer,
        ),
      ),
    );
  }
}

class _MicButton extends StatelessWidget {
  const _MicButton({
    required this.level,
    required this.running,
    required this.busy,
    required this.tooltip,
    required this.onTap,
  });

  final double level;
  final bool running;
  final bool busy;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final intensity = running ? (0.18 + level * 0.5).clamp(0.18, 0.68) : 0.0;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          onTap: busy ? null : onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: running ? cs.primary.withValues(alpha: 0.85) : cs.primary,
              boxShadow: [
                BoxShadow(
                  color: cs.primary.withValues(alpha: intensity),
                  blurRadius: 24,
                  spreadRadius: 6,
                ),
              ],
            ),
            child: busy
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: cs.onPrimary,
                    ),
                  )
                : Icon(
                    running ? lucide.Lucide.Square : lucide.Lucide.Mic,
                    size: running ? 22 : 26,
                    color: cs.onPrimary,
                  ),
          ),
        ),
      ),
    );
  }
}
