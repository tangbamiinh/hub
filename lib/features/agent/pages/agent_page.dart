import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show listEquals;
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
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../services/agent_conversation.dart';
import '../services/agent_engine.dart';
import '../services/agent_prompt.dart';
import '../services/agent_settings.dart';
import '../widgets/agent_bubble.dart';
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
    _defaultProviderKey =
        assistant?.chatModelProvider ?? settings.currentModelProvider;
    _defaultModelId = assistant?.chatModelId ?? settings.currentModelId;
    _providerKey = _defaultProviderKey;
    _modelId = _defaultModelId;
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
      _providerKey = settings.providerKey ?? _defaultProviderKey;
      _modelId = settings.modelId ?? _defaultModelId;
    });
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

  AgentEngine _buildEngine() {
    return AgentEngine(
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

  /// Stops the reply in flight, drops the pending sentences and goes back to
  /// listening. Tapping is the only interrupt: v1 is half-duplex, with no AEC.
  Future<void> _interrupt() async {
    final engine = _engine;
    if (engine == null) return;
    final tts = context.read<TtsProvider>();
    engine.interrupt();
    final id = _requestId;
    if (id != null) ChatApiService.cancelRequest(id);
    await tts.stop();
    HapticFeedback.lightImpact();
  }

  Future<void> _stopSession() async {
    final engine = _engine;
    if (engine == null || !engine.isRunning) return;
    final tts = context.read<TtsProvider>();
    await engine.stop();
    await _releaseAudioRoute();
    ScreenWakelock.release();
    final id = _requestId;
    if (id != null) ChatApiService.cancelRequest(id);
    await tts.stop();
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
    _engine?.clear();
    _lastTurnCount = 0;
    if (mounted) setState(() => _setupError = null);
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
    if (!mounted) return;
    setState(() {
      _settings = saved;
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
    final turns = engine?.turns ?? const <AgentTurn>[];
    final running = engine?.isRunning ?? false;
    final phase = engine?.phase ?? AgentPhase.idle;
    final errorText = _setupError ?? _engineError(engine);
    final status = _statusText(l10n, engine, phase);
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
                    color: cs.onSurface.withValues(alpha: 0.6),
                  ),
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
