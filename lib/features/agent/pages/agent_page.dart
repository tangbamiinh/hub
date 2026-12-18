import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/models/reasoning_request.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/tts_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/api/stream/stream_chunk.dart';
import '../../../core/services/screen_wakelock.dart';
import '../../../icons/lucide_adapter.dart' as lucide;
import '../../../shared/widgets/ios_tactile.dart';
import '../services/agent_engine.dart';
import '../services/agent_conversation.dart';
import '../services/agent_prompt.dart';
import '../services/agent_settings.dart';
import '../widgets/agent_bubble.dart';
import '../../interpreter/services/interpreter_asr.dart';
import '../../interpreter/services/interpreter_audio_route.dart';

/// Personal voice agent: speak, get a text reply (M1), then a spoken one (M2).
///
/// The pipeline is mic -> energy VAD -> ASR -> Umans stream -> bubbles. The
/// interpreter's capture and segmentation state machine is reused through
/// [AgentEngine]; the interpreter lane itself stays untouched.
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
  String? _providerKey;
  String? _modelId;
  String? _setupError;
  String? _requestId;
  bool _starting = false;
  static const AgentConversation _conversation = AgentConversation();
  InterpreterAudioSnapshot _audio = const InterpreterAudioSnapshot.empty();
  final ScrollController _scroll = ScrollController();
  int _lastTurnCount = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSettings());
    final settings = context.read<SettingsProvider>();
    final assistant = context.read<AssistantProvider>().currentAssistant;
    _providerKey =
        _settings.providerKey ??
        assistant?.chatModelProvider ??
        settings.currentModelProvider;
    _modelId =
        _settings.modelId ?? assistant?.chatModelId ?? settings.currentModelId;
  }

  @override
  void dispose() {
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
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _audio = audio;
      if (settings.providerKey != null && settings.modelId != null) {
        _providerKey = settings.providerKey;
        _modelId = settings.modelId;
      }
    });
  }

  Future<void> _start() async {
    if (_starting) return;
    final settings = context.read<SettingsProvider>();
    final service = settings.selectedAsrService;
    if (service == null) {
      setState(
        () => _setupError =
            'Add a cloud speech service in Settings → TTS (Voice Services).',
      );
      return;
    }
    if (_providerKey == null || _modelId == null) {
      setState(() => _setupError = 'No chat model is selected.');
      return;
    }
    setState(() {
      _starting = true;
      _setupError = null;
    });
    try {
      await _applyAudioRoute();
      final recognizer = _recognizer ??= InterpreterRecognizer.from(
        service,
        pool: _settings.languages,
      );
      final microphone = _microphone ??= InterpreterMicrophone();
      final engine = _engine ??= _buildEngine(recognizer, microphone);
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

  bool get _outputIsHeadset => _audio.output(null)?.isHeadset ?? false;

  /// Puts the session on the communication route, the same route the
  /// interpreter uses, so replies play as VOICE_COMMUNICATION.
  Future<void> _applyAudioRoute() async {
    await InterpreterAudioRoute.select(inputId: null, outputId: null);
    if (!mounted) return;
    final output = _audio.output(null);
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

  AgentEngine _buildEngine(
    InterpreterRecognizer recognizer,
    InterpreterMicrophone microphone,
  ) {
    return AgentEngine(
        sampleRate: recognizer.sampleRate,
        openMicrophone: () => microphone.open(recognizer.sampleRate),
        closeMicrophone: microphone.close,
        recognize: recognizer.transcribe,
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

  Stream<String> _respond(List<AgentTurn> history, String text) async* {
    final settings = context.read<SettingsProvider>();
    final providerKey = _providerKey;
    final modelId = _modelId;
    if (providerKey == null || modelId == null) {
      throw StateError('no chat model');
    }
    final prompt = renderAgentSystemPrompt(
      _settings.systemPrompt,
      replyLanguage: _settings.replyLanguage,
    );
    final requestId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
    _requestId = requestId;
    final stream = ChatApiService.sendMessageStream(
      config: settings.getProviderConfig(providerKey),
      modelId: modelId,
      messages: buildAgentMessages(
        systemPrompt: prompt,
        history: _conversation.selectHistory(history),
        userText: text,
      ),
      // Voice turns must not wait for a reasoning pass before the first token.
      reasoning: ReasoningRequest.off,
      temperature: 0.4,
      maxTokens: _settings.maxReplyTokens,
      requestTimeout: _replyTimeout,
      requestId: requestId,
      textOnly: true,
      parseMarkdownImageLinks: false,
    );
    try {
      await for (final chunk in stream) {
        if (chunk is TextDelta) yield chunk.text;
      }
    } finally {
      if (_requestId == requestId) _requestId = null;
    }
  }

  Future<void> _toggle() async {
    final engine = _engine;
    if (engine != null && engine.isRunning) {
      await engine.stop();
      await _releaseAudioRoute();
      ScreenWakelock.release();
      final id = _requestId;
      if (id != null) ChatApiService.cancelRequest(id);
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
    final engine = _engine;
    if (engine != null && engine.isRunning) {
      await engine.stop();
      await _releaseAudioRoute();
      ScreenWakelock.release();
      final id = _requestId;
      if (id != null) ChatApiService.cancelRequest(id);
    }
    await tts.stop();
    engine?.clear();
    _lastTurnCount = 0;
    if (mounted) setState(() => _setupError = null);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final engine = _engine;
    final turns = engine?.turns ?? const <AgentTurn>[];
    final running = engine?.isRunning ?? false;
    final phase = engine?.phase ?? AgentPhase.idle;
    final status = _setupError ?? _statusText(engine, phase);
    return Scaffold(
      appBar: AppBar(
        leading: Tooltip(
          // TODO(M4): move to the ARB once the agent strings are localized.
          message: 'Back',
          child: IosIconButton(
            icon: lucide.Lucide.ArrowLeft,
            color: cs.onSurface,
            size: 22,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        // TODO(M4): localize the title.
        title: const Text('Voice agent'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: IosIconButton(
              icon: lucide.Lucide.SquarePen,
              size: 20,
              padding: const EdgeInsets.all(8),
              // TODO(M4): move to the ARB once the agent strings are localized.
              tooltip: 'New session',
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
                  ? _EmptyState(
                      hint:
                          'Tap the microphone and speak. The reply appears here.',
                    )
                  : ListView.separated(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      itemCount: turns.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (_, index) =>
                          AgentBubble(turn: turns[index]),
                    ),
            ),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: _setupError != null
                        ? cs.error
                        : cs.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              child: _MicButton(
                level: engine?.level ?? 0,
                running: running,
                busy: _starting,
                tooltip: running ? 'Stop listening' : 'Start listening',
                onTap: _toggle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _statusText(AgentEngine? engine, AgentPhase phase) {
    final error = engine?.error;
    if (error != null && error.isNotEmpty) return error;
    return switch (phase) {
      AgentPhase.listening => 'Listening…',
      AgentPhase.thinking => 'Thinking…',
      AgentPhase.speaking => 'Speaking…',
      // TODO(M4): localize the status labels.
      AgentPhase.failed => error ?? '',
      AgentPhase.idle => '',
    };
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
