import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/models/translation_language.dart';
import '../../../core/providers/assistant_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/providers/tts_provider.dart';
import '../../../core/services/api/chat_api_service.dart';
import '../../../core/services/api/stream/stream_chunk.dart';
import '../../../core/services/screen_wakelock.dart';
import '../../../icons/lucide_adapter.dart' as lucide;
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../../../theme/app_font_weights.dart';
import '../../home/widgets/model_icon.dart';
import '../../model/widgets/model_select_sheet.dart' show showModelSelector;
import '../../settings/widgets/language_select_sheet.dart'
    show languageDisplayName, showLanguageSelector;
import '../services/interpreter_asr.dart';
import '../services/interpreter_engine.dart';
import '../services/interpreter_languages.dart';

/// Live speech-to-speech translation.
///
/// This is the text translate page's sibling, not its replacement: the same
/// translate model and prompt, the same languages, but the input is the
/// microphone and the output is spoken. Every sentence becomes a turn the user
/// can read afterwards, so a misheard word is visible instead of lost.
class InterpreterPage extends StatefulWidget {
  const InterpreterPage({super.key});

  @override
  State<InterpreterPage> createState() => _InterpreterPageState();
}

class _InterpreterPageState extends State<InterpreterPage> {
  late LanguageOption _source;
  late LanguageOption _target;
  String? _providerKey;
  String? _modelId;
  String? _setupError;

  InterpreterEngine? _engine;
  InterpreterMicrophone? _microphone;
  InterpreterRecognizer? _recognizer;
  String? _requestId;
  final ScrollController _scroll = ScrollController();
  bool _starting = false;
  bool _carryContext = true;
  bool _showSource = true;
  List<String> _languages = List<String>.of(InterpreterLanguagePool.defaults);

  @override
  void initState() {
    super.initState();
    unawaited(_loadLanguages());
    final settings = context.read<SettingsProvider>();
    final assistant = context.read<AssistantProvider>().currentAssistant;
    _source = _autoLanguage;
    _target =
        _languageForCode(settings.translateTargetLang ?? '') ?? _defaultTarget;
    _providerKey =
        settings.translateModelProvider ??
        assistant?.chatModelProvider ??
        settings.currentModelProvider;
    _modelId =
        settings.translateModelId ??
        assistant?.chatModelId ??
        settings.currentModelId;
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

  static const LanguageOption _autoLanguage = LanguageOption(
    code: 'auto',
    displayName: 'Auto detect',
    nativeName: 'Auto',
    flag: '🌐',
  );

  static const LanguageOption _defaultTarget = LanguageOption(
    code: 'en',
    displayName: 'English',
    nativeName: 'English',
    flag: '🇺🇸',
  );

  LanguageOption? _languageForCode(String code) {
    if (code.isEmpty || code == 'auto') return null;
    for (final language in supportedLanguages) {
      if (language.code == code) return language;
    }
    // The recogniser pool speaks ISO-639 while the catalogue uses locales.
    const poolToCatalogue = {'zh': 'zh-CN', 'en': 'en', 'vi': 'vi'};
    final alias = poolToCatalogue[code];
    if (alias != null && alias != code) return _languageForCode(alias);
    return null;
  }

  /// The chip draws the flag itself, so this is the name only -- prefixing it
  /// here is how the flag ended up rendered twice.
  String _languageName(LanguageOption language) {
    if (language.code == 'auto') return language.displayName;
    return languageDisplayName(AppLocalizations.of(context)!, language);
  }

  Future<void> _start() async {
    if (_starting) return;
    final settings = context.read<SettingsProvider>();
    final service = settings.selectedAsrService;
    if (service == null) {
      setState(
        () => _setupError = AppLocalizations.of(
          context,
        )!.interpreterPageNeedsSpeechService,
      );
      return;
    }
    if (_providerKey == null || _modelId == null) {
      setState(
        () => _setupError = AppLocalizations.of(
          context,
        )!.homePagePleaseSetupTranslateModel,
      );
      return;
    }
    setState(() {
      _starting = true;
      _setupError = null;
    });
    try {
      _recognizer ??= InterpreterRecognizer.from(service, pool: _languages);
      final microphone = _microphone ??= InterpreterMicrophone();
      final engine = _engine ??= _buildEngine(_recognizer!, microphone);
      engine
        ..sourceLanguage = _source.code
        ..targetLanguage = _target.code;
      await engine.start();
      if (engine.isRunning) ScreenWakelock.acquire();
      if (!mounted) return;
      if (engine.error != null) {
        setState(() => _setupError = engine.error);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _setupError = '$e');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  InterpreterEngine _buildEngine(
    InterpreterRecognizer recognizer,
    InterpreterMicrophone microphone,
  ) {
    final engine = InterpreterEngine(
      sampleRate: recognizer.sampleRate,
      openMicrophone: () => microphone.open(recognizer.sampleRate),
      closeMicrophone: microphone.close,
      recognize: recognizer.transcribe,
      translate: _translate,
      speak: _speak,
    )..addListener(_onEngineChanged);
    return engine;
  }

  void _onEngineChanged() {
    if (!mounted) return;
    setState(() {});
    final engine = _engine;
    if (engine == null) return;
    // Keep the pair on screen in sync with the engine's auto-swap.
    final swappedSource = _languageForCode(engine.sourceLanguage) ?? _source;
    final swappedTarget = _languageForCode(engine.targetLanguage) ?? _target;
    if (swappedSource.code != _source.code) _source = swappedSource;
    if (swappedTarget.code != _target.code) _target = swappedTarget;
    if (engine.turns.length != _lastTurnCount) {
      _lastTurnCount = engine.turns.length;
      _scrollToBottom();
    }
  }

  int _lastTurnCount = 0;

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

  Stream<String> _translate(
    String text,
    String targetCode,
    List<InterpreterTurn> recent,
  ) async* {
    final settings = context.read<SettingsProvider>();
    final providerKey = _providerKey;
    final modelId = _modelId;
    if (providerKey == null || modelId == null) {
      throw StateError('no translation model');
    }
    final l10n = AppLocalizations.of(context)!;
    final language = _languageForCode(targetCode) ?? _defaultTarget;
    final prompt = settings.translatePrompt
        .replaceAll('{source_text}', text)
        .replaceAll('{target_lang}', languageDisplayName(l10n, language));
    final requestId = 'interpreter-${DateTime.now().microsecondsSinceEpoch}';
    _requestId = requestId;
    final stream = ChatApiService.sendMessageStream(
      config: settings.getProviderConfig(providerKey),
      modelId: modelId,
      messages: _messagesFor(prompt, recent),
      reasoning: settings.translateGenerationReasoningFor(
        context.read<AssistantProvider>().currentAssistant,
      ),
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

  /// The translator sees the earlier turns as a system message, never inside
  /// the user message: the default translate prompt ends in "translate the
  /// `<source_text>` section", so anything else in that message risks being
  /// translated too. The block carries both languages of each past turn, which
  /// is what lets names and terminology survive a language swap.
  List<Map<String, String>> _messagesFor(
    String prompt,
    List<InterpreterTurn> recent,
  ) {
    if (!_carryContext || recent.isEmpty) {
      return [
        {'role': 'user', 'content': prompt},
      ];
    }
    final l10n = AppLocalizations.of(context)!;
    final block = StringBuffer()
      ..writeln(
        'Earlier turns from the same live interpretation session, oldest first.',
      )
      ..writeln(
        'Use them only for terminology, names, pronouns and register. '
        'Translate nothing from this block and do not mention it.',
      )
      ..writeln('<recent_turns>');
    for (final turn in recent) {
      block.writeln(
        '${_contextLabel(turn.sourceLanguage, l10n)}: ${turn.source}',
      );
      block.writeln(
        '${_contextLabel(turn.targetLanguage, l10n)}: ${turn.target.trim()}',
      );
    }
    block.write('</recent_turns>');
    return [
      {'role': 'system', 'content': block.toString()},
      {'role': 'user', 'content': prompt},
    ];
  }

  String _contextLabel(String code, AppLocalizations l10n) {
    final language = _languageForCode(code);
    if (language == null) return code.isEmpty ? 'source' : code;
    return languageDisplayName(l10n, language);
  }

  Future<void> _speak(String text) {
    return context.read<TtsProvider>().speak(text, plainText: true);
  }

  Future<void> _toggle() async {
    final engine = _engine;
    if (engine != null && engine.isRunning) {
      await engine.stop();
      ScreenWakelock.release();
      final id = _requestId;
      if (id != null) ChatApiService.cancelRequest(id);
      if (mounted) setState(() {});
      return;
    }
    await _start();
    HapticFeedback.lightImpact();
  }

  Future<void> _pickSource() async {
    final language = await showLanguageSelector(
      context,
      languages: [_autoLanguage, ...supportedLanguages],
    );
    if (language == null || !mounted) return;
    setState(() => _source = language);
    _engine?.sourceLanguage = language.code;
  }

  Future<void> _pickTarget() async {
    final language = await showLanguageSelector(
      context,
      languages: supportedLanguages,
    );
    if (language == null || !mounted) return;
    setState(() => _target = language);
    _engine?.targetLanguage = language.code;
    await context.read<SettingsProvider>().setTranslateTargetLang(
      language.code,
    );
  }

  void _swap() {
    setState(() {
      final previous = _source;
      _source = _target;
      _target = previous.code == 'auto' ? _defaultTarget : previous;
    });
    final engine = _engine;
    if (engine != null) {
      engine.sourceLanguage = _source.code;
      engine.targetLanguage = _target.code;
    }
  }

  Future<void> _loadLanguages() async {
    try {
      final codes = await InterpreterLanguagePool.load();
      if (!mounted) return;
      setState(() => _languages = codes);
    } catch (e) {
      if (mounted) setState(() => _setupError = 'languages: $e');
    }
  }

  /// Picks which languages may be heard.
  ///
  /// One language is the strongest setting: it is pushed into the ASR request
  /// itself. Two or three keep the provider's own detection and rely on the
  /// script filter, which is the only lever every backend has.
  Future<void> _pickLanguages() async {
    final service = context.read<SettingsProvider>().selectedAsrService;
    final supported = service == null
        ? InterpreterLanguagePool.all
        : poolableLanguages(service);
    final picked = List<String>.of(_languages);
    final result = await showModalBottomSheet<List<String>>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        final l10n = AppLocalizations.of(sheetContext)!;
        return StatefulBuilder(
          builder: (context, setSheetState) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                  child: Text(
                    l10n.interpreterPageLanguages,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: AppFontWeights.emphasis,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Text(
                    l10n.interpreterPageLanguagesHint,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: cs.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                for (final code in InterpreterLanguagePool.all)
                  Builder(
                    builder: (_) {
                      final option = _languageForCode(code);
                      final label = option == null
                          ? code
                          : _languageName(option);
                      final canUse = supported.contains(code);
                      final selected = picked.contains(code);
                      return SwitchListTile.adaptive(
                        dense: true,
                        value: selected && canUse,
                        title: Text(
                          label,
                          style: TextStyle(
                            fontSize: 14,
                            color: canUse
                                ? cs.onSurface
                                : cs.onSurface.withValues(alpha: 0.35),
                          ),
                        ),
                        subtitle: canUse
                            ? null
                            : Text(
                                l10n.interpreterPageLanguagesUnsupported,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurface.withValues(alpha: 0.4),
                                ),
                              ),
                        onChanged: canUse
                            ? (value) {
                                if (value) {
                                  picked.add(code);
                                } else if (picked.length > 1) {
                                  picked.remove(code);
                                }
                                setSheetState(() {});
                              }
                            : null,
                      );
                    },
                  ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: FilledButton(
                    onPressed: () => Navigator.of(sheetContext).pop(picked),
                    child: Text(
                      MaterialLocalizations.of(sheetContext).okButtonLabel,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (result == null || !mounted) return;
    final sanitized = InterpreterLanguagePool.sanitize(result);
    setState(() {
      _languages = sanitized;
      // The next start builds a recognizer from the new pool.
      _recognizer = null;
    });
    try {
      await InterpreterLanguagePool.save(sanitized);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('languages: $e')));
      }
    }
    if (_engine?.isRunning ?? false) {
      await _engine?.stop();
      if (!mounted) return;
      setState(() {});
    }
  }

  Future<void> _pickModel() async {
    final selection = await showModelSelector(
      context,
      initialProviderKey: _providerKey,
      initialModelId: _modelId,
    );
    if (selection == null || !mounted) return;
    setState(() {
      _providerKey = selection.providerKey;
      _modelId = selection.modelId;
    });
    await context.read<SettingsProvider>().setTranslateModel(
      selection.providerKey,
      selection.modelId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final engine = _engine;
    final running = engine?.isRunning ?? false;
    final cs = Theme.of(context).colorScheme;
    final turns = engine?.turns ?? const <InterpreterTurn>[];
    return Scaffold(
      appBar: AppBar(
        leading: Tooltip(
          message: l10n.settingsPageBackButton,
          child: IosIconButton(
            icon: lucide.Lucide.ArrowLeft,
            size: 22,
            padding: const EdgeInsets.all(8),
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ),
        title: Text(l10n.interpreterPageTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 2),
            child: IosIconButton(
              padding: const EdgeInsets.all(8),
              builder: (color) => Icon(
                lucide.Lucide.Globe,
                size: 21,
                color: _languages.length == InterpreterLanguagePool.all.length
                    ? color
                    : Theme.of(context).colorScheme.primary,
              ),
              onTap: _pickLanguages,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IosIconButton(
              padding: const EdgeInsets.all(8),
              builder: (color) => _providerKey == null || _modelId == null
                  ? Icon(lucide.Lucide.Bot, size: 22, color: color)
                  : CurrentModelIcon(
                      providerKey: _providerKey!,
                      modelId: _modelId!,
                      size: 22,
                      iconScale: 1,
                      withBackground: false,
                    ),
              onTap: _pickModel,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: _LanguageChip(
                      language: _source,
                      label: _languageName(_source),
                      onTap: _pickSource,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: IosIconButton(
                      icon: lucide.Lucide.RefreshCw,
                      size: 20,
                      padding: const EdgeInsets.all(8),
                      onTap: _swap,
                      tooltip: l10n.interpreterPageSwap,
                    ),
                  ),
                  Expanded(
                    child: _LanguageChip(
                      language: _target,
                      label: _languageName(_target),
                      onTap: _pickTarget,
                    ),
                  ),
                ],
              ),
            ),
            if (_setupError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: _Notice(text: _setupError!, color: cs.errorContainer),
              ),
            Expanded(
              child: turns.isEmpty
                  ? _EmptyState(hint: l10n.interpreterPageHint)
                  : ListView.separated(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      itemCount: turns.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (_, index) => _TurnTile(
                        turn: turns[index],
                        sourceLabel: _labelFor(turns[index].sourceLanguage),
                        targetLabel: _labelFor(turns[index].targetLanguage),
                        showSource: _showSource,
                      ),
                    ),
            ),
            _StatusBar(
              engine: engine,
              running: running,
              speaking: engine?.speakReplies ?? true,
              alternate: engine?.autoSwap ?? true,
              carryContext: _carryContext,
              showSource: _showSource,
              onShowSourceChanged: (value) {
                setState(() => _showSource = value);
              },
              onSpeakingChanged: (value) {
                engine?.speakReplies = value;
              },
              onAlternateChanged: (value) {
                engine?.autoSwap = value;
              },
              onCarryContextChanged: (value) {
                setState(() => _carryContext = value);
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              child: _MicButton(
                level: engine?.level ?? 0,
                running: running,
                busy: _starting,
                tooltip: running
                    ? l10n.interpreterPageStop
                    : l10n.interpreterPageStart,
                onTap: _toggle,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _labelFor(String code) {
    if (code == 'auto') return 'AUTO';
    return code.toUpperCase();
  }
}

class _LanguageChip extends StatelessWidget {
  const _LanguageChip({
    required this.language,
    required this.label,
    required this.onTap,
  });

  final LanguageOption language;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosCardPress(
      borderRadius: BorderRadius.circular(12),
      baseColor: Theme.of(context).cardColor,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Text(language.flag, style: const TextStyle(fontSize: 18)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: AppFontWeights.semibold,
              ),
            ),
          ),
          Icon(
            lucide.Lucide.ChevronDown,
            size: 16,
            color: cs.onSurface.withValues(alpha: 0.6),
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
              lucide.Lucide.Languages,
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

class _TurnTile extends StatelessWidget {
  const _TurnTile({
    required this.turn,
    required this.sourceLabel,
    required this.targetLabel,
    required this.showSource,
  });

  final InterpreterTurn turn;
  final String sourceLabel;
  final String targetLabel;
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showSource)
          Container(
            margin: const EdgeInsets.only(top: 4),
            width: 34,
            alignment: Alignment.center,
            child: Text(
              sourceLabel,
              style: TextStyle(
                fontSize: 9.5,
                letterSpacing: 0.6,
                fontWeight: AppFontWeights.emphasis,
                color: cs.onSurface.withValues(alpha: 0.4),
              ),
            ),
          ),
        Expanded(
          child: Container(
            padding: EdgeInsets.fromLTRB(12, showSource ? 10 : 12, 12, 12),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showSource) ...[
                  Text(
                    turn.source,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: cs.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (turn.failed)
                  Text(
                    turn.error ?? '',
                    style: TextStyle(fontSize: 13.5, color: cs.error),
                  )
                else if (turn.target.isEmpty)
                  Row(
                    children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        AppLocalizations.of(context)!.translating,
                        style: TextStyle(
                          fontSize: 13,
                          color: cs.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  )
                else
                  Text(
                    turn.target,
                    style: TextStyle(
                      fontSize: 16.5,
                      height: 1.35,
                      fontWeight: AppFontWeights.medium,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.engine,
    required this.running,
    required this.speaking,
    required this.alternate,
    required this.carryContext,
    required this.showSource,
    required this.onSpeakingChanged,
    required this.onAlternateChanged,
    required this.onCarryContextChanged,
    required this.onShowSourceChanged,
  });

  final InterpreterEngine? engine;
  final bool running;
  final bool speaking;
  final bool alternate;
  final bool carryContext;
  final bool showSource;
  final ValueChanged<bool> onSpeakingChanged;
  final ValueChanged<bool> onAlternateChanged;
  final ValueChanged<bool> onCarryContextChanged;
  final ValueChanged<bool> onShowSourceChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final phase = engine?.phase ?? InterpreterPhase.idle;
    // A recognition or translation failure does not change the phase -- the
    // engine keeps listening -- so the error has to win over the phase label,
    // otherwise a failing backend looks exactly like a silent room.
    final error = engine?.error;
    final status = error != null && error.isNotEmpty
        ? error
        : switch (phase) {
            InterpreterPhase.listening => l10n.interpreterPageListening,
            InterpreterPhase.translating => l10n.translating,
            InterpreterPhase.speaking => l10n.interpreterPageSpeaking,
            InterpreterPhase.failed => engine?.error ?? '',
            InterpreterPhase.idle => '',
          };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
      child: Column(
        children: [
          if (status.isNotEmpty)
            Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                color: cs.onSurface.withValues(alpha: 0.6),
              ),
            ),
          // Icon-only on purpose: four labelled toggles wrapped to two rows
          // and pushed the microphone down the screen.
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _MiniToggle(
                icon: lucide.Lucide.Volume2,
                label: l10n.interpreterPageSpeakReplies,
                value: speaking,
                onChanged: onSpeakingChanged,
              ),
              _MiniToggle(
                icon: lucide.Lucide.Repeat,
                label: l10n.interpreterPageAlternate,
                value: alternate,
                onChanged: onAlternateChanged,
              ),
              _MiniToggle(
                icon: lucide.Lucide.History,
                label: l10n.interpreterPageCarryContext,
                value: carryContext,
                onChanged: onCarryContextChanged,
              ),
              _MiniToggle(
                icon: lucide.Lucide.Eye,
                label: l10n.interpreterPageShowSource,
                value: showSource,
                onChanged: onShowSourceChanged,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniToggle extends StatelessWidget {
  const _MiniToggle({
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: label,
      child: Semantics(
        toggled: value,
        label: label,
        child: GestureDetector(
          onTap: () => onChanged(!value),
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Container(
              width: 34,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: value
                    ? cs.primary.withValues(alpha: 0.12)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                icon,
                size: 17,
                color: value
                    ? cs.primary
                    : cs.onSurface.withValues(alpha: 0.35),
              ),
            ),
          ),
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

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(text, style: const TextStyle(fontSize: 13, height: 1.35)),
    );
  }
}
