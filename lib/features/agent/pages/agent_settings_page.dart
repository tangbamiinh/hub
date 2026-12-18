import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/services/asr/asr_service_options.dart';
import '../../../icons/lucide_adapter.dart' as lucide;
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_font_weights.dart';
import '../../home/widgets/model_icon.dart';
import '../../interpreter/services/interpreter_audio_route.dart';
import '../../interpreter/services/interpreter_languages.dart';
import '../../interpreter/widgets/interpreter_language_sheet.dart';
import '../../model/widgets/model_select_sheet.dart' show showModelSelector;
import '../services/agent_settings.dart';

/// Settings for the personal voice agent.
///
/// A change is written the moment it is made, so the system back gesture keeps
/// it. The live page reads these values on the next turn; only the language
/// pool needs a fresh recognizer.
class AgentSettingsPage extends StatefulWidget {
  const AgentSettingsPage({
    super.key,
    required this.settings,
    required this.asrService,
  });

  final AgentSettings settings;
  final AsrServiceOptions? asrService;

  @override
  State<AgentSettingsPage> createState() => _AgentSettingsPageState();
}

class _AgentSettingsPageState extends State<AgentSettingsPage> {
  late final AgentSettings _settings = widget.settings.copy();
  InterpreterAudioSnapshot _audio = const InterpreterAudioSnapshot.empty();
  bool _loadingAudio = true;

  static const List<int> _replyChoices = [120, 220, 400, 800];
  static const List<int> _utteranceChoices = [10, 15, 20, 30];

  @override
  void initState() {
    super.initState();
    _loadAudio();
  }

  Future<void> _loadAudio() async {
    final audio = await InterpreterAudioRoute.list();
    if (!mounted) return;
    var dropped = false;
    setState(() {
      _audio = audio;
      _loadingAudio = false;
      if (audio.find(_settings.inputDeviceId) == null &&
          _settings.inputDeviceId != null) {
        _settings.inputDeviceId = null;
        _settings.inputDeviceLabel = null;
        dropped = true;
      }
      if (audio.find(_settings.outputDeviceId) == null &&
          _settings.outputDeviceId != null) {
        _settings.outputDeviceId = null;
        _settings.outputDeviceLabel = null;
        dropped = true;
      }
    });
    if (dropped) unawaited(_settings.save());
  }

  Future<void> _pickDevice({required bool input}) async {
    final l10n = AppLocalizations.of(context)!;
    final devices = input ? _audio.inputs : _audio.outputs;
    final currentId = input
        ? _settings.inputDeviceId
        : _settings.outputDeviceId;
    final picked = await showModalBottomSheet<int?>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(l10n.interpreterSettingsDefaultDevice),
              trailing: currentId == null
                  ? Icon(
                      lucide.Lucide.Check,
                      size: 18,
                      color: Theme.of(sheetContext).colorScheme.primary,
                    )
                  : null,
              onTap: () => Navigator.of(sheetContext).pop(-1),
            ),
            for (final device in devices)
              ListTile(
                title: Text(device.label),
                trailing: device.id == currentId
                    ? Icon(
                        lucide.Lucide.Check,
                        size: 18,
                        color: Theme.of(sheetContext).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(device.id),
              ),
            if (devices.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                child: Text(
                  l10n.interpreterSettingsDeviceUnavailable,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    _apply(() {
      if (input) {
        _settings.inputDeviceId = picked < 0 ? null : picked;
        _settings.inputDeviceLabel = picked < 0
            ? null
            : _audio.find(picked)?.label;
      } else {
        _settings.outputDeviceId = picked < 0 ? null : picked;
        _settings.outputDeviceLabel = picked < 0
            ? null
            : _audio.find(picked)?.label;
      }
    });
  }

  void _apply(VoidCallback mutate) {
    setState(mutate);
    unawaited(_settings.save());
  }

  void _close() {
    Navigator.of(context).pop(_settings);
  }

  Future<void> _pickModel() async {
    final l10n = AppLocalizations.of(context)!;
    final selection = await showModelSelector(
      context,
      initialProviderKey: _settings.providerKey,
      initialModelId: _settings.modelId,
      allowInherit: true,
      inheritLabel: l10n.agentSettingsModelDefault,
    );
    if (selection == null || !mounted) return;
    _apply(() {
      _settings.providerKey = selection.isInherit
          ? null
          : selection.providerKey;
      _settings.modelId = selection.isInherit ? null : selection.modelId;
    });
  }

  Future<void> _pickReplyLanguage() async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final code in AgentSettings.replyLanguageChoices)
              ListTile(
                title: Text(_replyLanguageLabel(l10n, code)),
                trailing: code == _settings.replyLanguage
                    ? Icon(
                        lucide.Lucide.Check,
                        size: 18,
                        color: Theme.of(sheetContext).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(code),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    _apply(() => _settings.replyLanguage = picked);
  }

  Future<void> _pickValue<T>({
    required String title,
    required List<T> values,
    required T current,
    required String Function(T) label,
    required void Function(T) onPicked,
  }) async {
    final picked = await showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              ),
            ),
            for (final value in values)
              ListTile(
                title: Text(label(value)),
                trailing: value == current
                    ? Icon(
                        lucide.Lucide.Check,
                        size: 18,
                        color: Theme.of(sheetContext).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(value),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    onPicked(picked);
  }

  Future<void> _pickMaxReply() async {
    final l10n = AppLocalizations.of(context)!;
    await _pickValue<int>(
      title: l10n.agentSettingsMaxReply,
      values: _replyChoices,
      current: _settings.maxReplyTokens,
      label: (value) => l10n.agentSettingsMaxReplyValue(value),
      onPicked: (value) => _apply(() => _settings.maxReplyTokens = value),
    );
  }

  Future<void> _pickMaxUtterance() async {
    final l10n = AppLocalizations.of(context)!;
    await _pickValue<int>(
      title: l10n.agentSettingsMaxUtterance,
      values: _utteranceChoices,
      current: _settings.maxUtteranceSeconds,
      label: (value) => l10n.agentSettingsMaxUtteranceValue(value),
      onPicked: (value) => _apply(() => _settings.maxUtteranceSeconds = value),
    );
  }

  Future<void> _pickLanguages() async {
    final supported = widget.asrService == null
        ? InterpreterLanguagePool.all
        : poolableLanguages(widget.asrService!);
    final result = await showInterpreterLanguageSheet(
      context,
      selected: _settings.languages,
      supported: supported,
    );
    if (result == null || !mounted) return;
    _apply(() {
      _settings.languages = InterpreterLanguagePool.sanitize(result);
    });
  }

  Future<void> _editPrompt() async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _PromptDialog(initial: _settings.systemPrompt ?? ''),
    );
    if (result == null || !mounted) return;
    final text = result.trim();
    _apply(() => _settings.systemPrompt = text.isEmpty ? null : text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final hasModel = _settings.providerKey != null && _settings.modelId != null;
    final prompt = _settings.systemPrompt?.trim();
    final modelSubtitle = _settings.modelId ?? l10n.agentSettingsModelDefault;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.agentSettingsTitle),
        actions: [
          TextButton(
            onPressed: _close,
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _SectionHeader(l10n.interpreterSettingsAudio),
          ListTile(
            title: Text(l10n.interpreterSettingsInput),
            subtitle: Text(
              _settings.inputDeviceLabel ??
                  l10n.interpreterSettingsDefaultDevice,
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _loadingAudio ? null : () => _pickDevice(input: true),
          ),
          ListTile(
            title: Text(l10n.interpreterSettingsOutput),
            subtitle: Text(
              _settings.outputDeviceLabel ??
                  l10n.interpreterSettingsDefaultDevice,
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _loadingAudio ? null : () => _pickDevice(input: false),
          ),
          if (_audio.output(_settings.outputDeviceId)?.isHeadset ?? false)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                l10n.interpreterSettingsHeadsetHint,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: cs.onSurface.withValues(alpha: 0.55),
                ),
              ),
            ),
          if (!_audio.selectable && !_loadingAudio)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                l10n.interpreterSettingsRouteUnsupported,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: cs.onSurface.withValues(alpha: 0.55),
                ),
              ),
            ),
          _SectionHeader(l10n.agentSettingsVoice),
          SwitchListTile.adaptive(
            value: _settings.speakReplies,
            title: Text(l10n.agentSettingsSpeakReplies),
            onChanged: (value) => _apply(() => _settings.speakReplies = value),
          ),
          SwitchListTile.adaptive(
            value: _settings.showTranscript,
            title: Text(l10n.agentSettingsShowTranscript),
            onChanged: (value) =>
                _apply(() => _settings.showTranscript = value),
          ),
          _SectionHeader(l10n.agentSettingsConversation),
          ListTile(
            leading: hasModel
                ? CurrentModelIcon(
                    providerKey: _settings.providerKey,
                    modelId: _settings.modelId,
                    size: 24,
                    withBackground: false,
                  )
                : Icon(
                    lucide.Lucide.Bot,
                    size: 22,
                    color: cs.onSurface.withValues(alpha: 0.6),
                  ),
            title: Text(l10n.agentSettingsModel),
            subtitle: Text(
              modelSubtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _pickModel,
          ),
          ListTile(
            title: Text(l10n.agentSettingsReplyLanguage),
            subtitle: Text(_replyLanguageLabel(l10n, _settings.replyLanguage)),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _pickReplyLanguage,
          ),
          ListTile(
            title: Text(l10n.interpreterPageLanguages),
            subtitle: Text(_languagesLabel(l10n)),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _pickLanguages,
          ),
          ListTile(
            title: Text(l10n.agentSettingsPrompt),
            subtitle: Text(
              prompt == null || prompt.isEmpty
                  ? l10n.agentSettingsPromptDefault
                  : prompt,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _editPrompt,
          ),
          _SectionHeader(l10n.agentSettingsLimits),
          ListTile(
            title: Text(l10n.agentSettingsMaxReply),
            subtitle: Text(
              l10n.agentSettingsMaxReplyValue(_settings.maxReplyTokens),
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _pickMaxReply,
          ),
          ListTile(
            title: Text(l10n.agentSettingsMaxUtterance),
            subtitle: Text(
              l10n.agentSettingsMaxUtteranceValue(
                _settings.maxUtteranceSeconds,
              ),
            ),
            trailing: Icon(
              lucide.Lucide.ChevronRight,
              size: 18,
              color: cs.onSurface.withValues(alpha: 0.45),
            ),
            onTap: _pickMaxUtterance,
          ),
        ],
      ),
    );
  }

  String _replyLanguageLabel(AppLocalizations l10n, String code) {
    switch (code) {
      case 'en':
        return l10n.languageDisplayEnglish;
      case 'vi':
        return l10n.languageDisplayVietnamese;
      case 'zh':
        return l10n.languageDisplaySimplifiedChinese;
      default:
        return l10n.agentSettingsReplyLanguageAuto;
    }
  }

  String _languagesLabel(AppLocalizations l10n) {
    return _settings.languages
        .map((code) => _replyLanguageLabel(l10n, code))
        .join(' · ');
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          letterSpacing: 0.8,
          fontWeight: AppFontWeights.emphasis,
          color: cs.onSurface.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}

/// Owns the prompt controller so it outlives the dialog's exit animation.
class _PromptDialog extends StatefulWidget {
  const _PromptDialog({required this.initial});

  final String initial;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(l10n.agentSettingsPrompt),
      content: TextField(
        controller: _controller,
        minLines: 3,
        maxLines: 6,
        decoration: InputDecoration(hintText: l10n.agentSettingsPromptHint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(''),
          child: Text(l10n.agentSettingsPromptReset),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}
