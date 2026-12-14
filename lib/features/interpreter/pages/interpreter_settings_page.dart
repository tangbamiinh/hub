import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/services/asr/asr_service_options.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_font_weights.dart';
import '../services/interpreter_audio_route.dart';
import '../services/interpreter_languages.dart';
import '../services/interpreter_settings.dart';
import '../widgets/interpreter_language_sheet.dart';

/// Settings for the realtime interpreter.
///
/// The live screen keeps only what has to be reachable mid-sentence -- the pair
/// and the microphone. Everything that can be decided beforehand (routing, what
/// gets spoken, how much context rides along) moved here.
class InterpreterSettingsPage extends StatefulWidget {
  const InterpreterSettingsPage({
    super.key,
    required this.settings,
    required this.asrService,
  });

  final InterpreterSettings settings;
  final AsrServiceOptions? asrService;

  @override
  State<InterpreterSettingsPage> createState() =>
      _InterpreterSettingsPageState();
}

class _InterpreterSettingsPageState extends State<InterpreterSettingsPage> {
  late final InterpreterSettings _settings = widget.settings.copy();
  InterpreterAudioSnapshot _audio = const InterpreterAudioSnapshot.empty();
  bool _loadingAudio = true;

  @override
  void initState() {
    super.initState();
    _loadAudio();
  }

  Future<void> _loadAudio() async {
    final audio = await InterpreterAudioRoute.list();
    if (!mounted) return;
    setState(() {
      _audio = audio;
      _loadingAudio = false;
      // A device that is gone (headset unplugged) silently falls back to the
      // system default instead of leaving a stale selection in place.
      if (audio.find(_settings.inputDeviceId) == null) {
        _settings.inputDeviceId = null;
        _settings.inputDeviceLabel = null;
      }
      if (audio.find(_settings.outputDeviceId) == null) {
        _settings.outputDeviceId = null;
        _settings.outputDeviceLabel = null;
      }
    });
  }

  /// A change is written the moment it is made.
  ///
  /// The screen used to persist only on OK, so flipping a toggle and then using
  /// the system back gesture silently threw the change away -- which reads as
  /// "this screen does not remember anything".
  void _apply(VoidCallback mutate) {
    setState(mutate);
    unawaited(_settings.save());
  }

  void _close() {
    Navigator.of(context).pop(_settings);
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
                  ? const Icon(Icons.check, size: 18)
                  : null,
              onTap: () => Navigator.of(sheetContext).pop(-1),
            ),
            for (final device in devices)
              ListTile(
                title: Text(device.label),
                trailing: device.id == currentId
                    ? const Icon(Icons.check, size: 18)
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

  Future<void> _pickContextTurns() async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await showModalBottomSheet<int>(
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
                  l10n.interpreterPageCarryContext,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: AppFontWeights.semibold,
                  ),
                ),
              ),
            ),
            for (final turns in InterpreterSettings.contextChoices)
              ListTile(
                title: Text(
                  turns <= 0
                      ? l10n.interpreterSettingsContextOff
                      : l10n.interpreterSettingsContextTurns(turns),
                ),
                trailing: turns == _settings.contextTurns
                    ? Icon(
                        Icons.check,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(turns),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    _apply(() => _settings.contextTurns = picked);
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final inputLabel =
        _settings.inputDeviceLabel ?? l10n.interpreterSettingsDefaultDevice;
    final outputLabel =
        _settings.outputDeviceLabel ?? l10n.interpreterSettingsDefaultDevice;
    final output = _audio.output(_settings.outputDeviceId);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.interpreterSettingsTitle),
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
            subtitle: Text(inputLabel),
            trailing: const Icon(Icons.chevron_right, size: 18),
            onTap: _loadingAudio ? null : () => _pickDevice(input: true),
          ),
          ListTile(
            title: Text(l10n.interpreterSettingsOutput),
            subtitle: Text(outputLabel),
            trailing: const Icon(Icons.chevron_right, size: 18),
            onTap: _loadingAudio ? null : () => _pickDevice(input: false),
          ),
          if (output?.isHeadset ?? false)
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
          _SectionHeader(l10n.interpreterSettingsBehaviour),
          SwitchListTile.adaptive(
            value: _settings.speakReplies,
            title: Text(l10n.interpreterPageSpeakReplies),
            onChanged: (value) => _apply(() => _settings.speakReplies = value),
          ),
          SwitchListTile.adaptive(
            value: _settings.alternate,
            title: Text(l10n.interpreterPageAlternate),
            onChanged: (value) => _apply(() => _settings.alternate = value),
          ),
          ListTile(
            title: Text(l10n.interpreterPageCarryContext),
            subtitle: Text(
              _settings.contextTurns <= 0
                  ? l10n.interpreterSettingsContextOff
                  : l10n.interpreterSettingsContextTurns(
                      _settings.contextTurns,
                    ),
            ),
            trailing: const Icon(Icons.chevron_right, size: 18),
            onTap: _pickContextTurns,
          ),
          SwitchListTile.adaptive(
            value: _settings.showSource,
            title: Text(l10n.interpreterPageShowSource),
            onChanged: (value) => _apply(() => _settings.showSource = value),
          ),
          SwitchListTile.adaptive(
            value: _settings.modelThinking,
            title: Text(l10n.interpreterSettingsThinking),
            subtitle: Text(
              l10n.interpreterSettingsThinkingHint,
              style: TextStyle(
                fontSize: 12,
                height: 1.3,
                color: cs.onSurface.withValues(alpha: 0.55),
              ),
            ),
            onChanged: (value) => _apply(() => _settings.modelThinking = value),
          ),
          _SectionHeader(l10n.interpreterPageLanguages),
          ListTile(
            title: Text(l10n.interpreterPageLanguages),
            subtitle: Text(_languagesLabel()),
            trailing: const Icon(Icons.chevron_right, size: 18),
            onTap: _pickLanguages,
          ),
        ],
      ),
    );
  }

  String _languagesLabel() {
    final l10n = AppLocalizations.of(context)!;
    return _settings.languages
        .map((code) => _languageName(l10n, code))
        .join(' · ');
  }

  String _languageName(AppLocalizations l10n, String code) {
    switch (code) {
      case 'en':
        return l10n.languageDisplayEnglish;
      case 'vi':
        return l10n.languageDisplayVietnamese;
      case 'zh':
        return l10n.languageDisplaySimplifiedChinese;
      default:
        return code;
    }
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
