import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/media_provider.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/media/media_tool_executor.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_switch.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../theme/app_font_weights.dart';

/// Settings → Media generation.
///
/// One card per kind, each holding zero or more providers. Credentials are
/// stored with the rest of the settings JSON (`media_providers_v1`) and are
/// never displayed back in full.
class MediaGenerationPage extends StatelessWidget {
  const MediaGenerationPage({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final providers = context
        .select<SettingsProvider, List<MediaProviderOptions>>(
          (settings) => settings.mediaProviders,
        );

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        title: Text(l10n.mediaGenerationTitle),
        actions: [
          IconButton(
            tooltip: l10n.mediaAddProvider,
            icon: const Icon(Lucide.Plus, size: 20),
            onPressed: () => _pickKindAndAdd(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
            child: Text(
              l10n.mediaGenerationSubtitle,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          for (final kind in MediaKind.values) ...[
            _KindHeader(kind: kind),
            const SizedBox(height: 6),
            _KindCard(kind: kind, providers: providers),
            const SizedBox(height: 18),
          ],
        ],
      ),
    );
  }

  Future<void> _pickKindAndAdd(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final kind = await showModalBottomSheet<MediaKind>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final kind in MediaKind.values)
              ListTile(
                leading: Icon(_iconFor(kind), size: 20),
                title: Text(switch (kind) {
                  MediaKind.image => l10n.mediaKindImage,
                  MediaKind.video => l10n.mediaKindVideo,
                  MediaKind.music => l10n.mediaKindMusic,
                }),
                onTap: () => Navigator.of(sheetContext).pop(kind),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (kind == null || !context.mounted) return;
    await _edit(context, kind: kind, existing: null);
  }
}

class _KindHeader extends StatelessWidget {
  const _KindHeader({required this.kind});

  final MediaKind kind;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(
        children: [
          Icon(_iconFor(kind), size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            switch (kind) {
              MediaKind.image => l10n.mediaKindImage,
              MediaKind.video => l10n.mediaKindVideo,
              MediaKind.music => l10n.mediaKindMusic,
            },
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: AppFontWeights.semibold,
            ),
          ),
        ],
      ),
    );
  }
}

class _KindCard extends StatelessWidget {
  const _KindCard({required this.kind, required this.providers});

  final MediaKind kind;
  final List<MediaProviderOptions> providers;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final mine = providers.where((provider) => provider.kind == kind).toList();
    if (mine.isEmpty) {
      return SectionCard(
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _edit(context, kind: kind, existing: null),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: Row(
              children: [
                Icon(Lucide.Plus, size: 18, color: cs.primary),
                const SizedBox(width: 10),
                Text(
                  l10n.mediaAddProvider,
                  style: TextStyle(
                    color: cs.primary,
                    fontWeight: AppFontWeights.medium,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final settings = context.read<SettingsProvider>();
    return SectionCard(
      dividers: true,
      children: [
        for (final provider in mine)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _edit(context, kind: kind, existing: provider),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          provider.name.isEmpty ? provider.type : provider.name,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: AppFontWeights.medium),
                        ),
                        Text(
                          [
                            provider.type,
                            if (provider.model.isNotEmpty) provider.model,
                            if (!provider.isConfigured)
                              l10n.mediaValidationRequired,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.mediaProviderTest,
                    icon: const Icon(Lucide.Activity, size: 18),
                    onPressed: () => _testProvider(context, provider, l10n),
                  ),
                  IosSwitch(
                    value: provider.enabled,
                    onChanged: (value) {
                      final next = [
                        for (final item in settings.mediaProviders)
                          if (item.id == provider.id)
                            item.copyWith(enabled: value)
                          else
                            item,
                      ];
                      settings.setMediaProviders(next);
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> _testProvider(
  BuildContext context,
  MediaProviderOptions provider,
  AppLocalizations l10n,
) async {
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(SnackBar(content: Text('${l10n.mediaProviderTest}…')));
  final message = await MediaToolExecutor.probe(provider);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(content: Text('${l10n.mediaProviderTest} — $message')),
  );
}

Future<void> _edit(
  BuildContext context, {
  required MediaKind kind,
  required MediaProviderOptions? existing,
}) async {
  final result = await showModalBottomSheet<MediaProviderOptions?>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => _ProviderEditor(kind: kind, existing: existing),
  );
  if (result == null || !context.mounted) return;
  final settings = context.read<SettingsProvider>();
  const deletePrefix = '__delete__';
  if (result.id.startsWith(deletePrefix)) {
    final removedId = result.id.substring(deletePrefix.length);
    await settings.setMediaProviders([
      for (final provider in settings.mediaProviders)
        if (provider.id != removedId) provider,
    ]);
    return;
  }
  final next = <MediaProviderOptions>[
    for (final provider in settings.mediaProviders)
      if (provider.id != result.id) provider,
    result,
  ];
  await settings.setMediaProviders(next);
}

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({required this.kind, required this.existing});

  final MediaKind kind;
  final MediaProviderOptions? existing;

  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

class _ProviderEditorState extends State<_ProviderEditor> {
  late final MediaProviderOptions _initial;
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _apiKey;
  late final TextEditingController _model;
  late final TextEditingController _aspect;
  late final TextEditingController _resolution;
  late final TextEditingController _duration;
  late String _type;
  late bool _enabled;
  bool _showKey = false;
  String? _error;

  List<String> get _types => switch (widget.kind) {
    MediaKind.image => const ['openai', 'aliyun'],
    MediaKind.video => const ['vllmomni', 'minimax'],
    MediaKind.music => const ['yue2'],
  };

  @override
  void initState() {
    super.initState();
    _initial =
        widget.existing ??
        MediaProviderOptions(
          id: 'media_${widget.kind.wireName}_${DateTime.now().microsecondsSinceEpoch}',
          name: '',
          kind: widget.kind,
          type: _types.first,
          baseUrl: '',
          apiKey: '',
          model: '',
          durationSeconds: switch (widget.kind) {
            MediaKind.video => 5,
            MediaKind.music => 60,
            MediaKind.image => 0,
          },
        );
    _type = _types.contains(_initial.type) ? _initial.type : _types.first;
    _enabled = _initial.enabled;
    _name = TextEditingController(text: _initial.name);
    _baseUrl = TextEditingController(text: _initial.baseUrl);
    _apiKey = TextEditingController(text: _initial.apiKey);
    _model = TextEditingController(text: _initial.model);
    _aspect = TextEditingController(text: _initial.aspectRatio);
    _resolution = TextEditingController(text: _initial.resolution);
    _duration = TextEditingController(
      text: _initial.durationSeconds > 0 ? '${_initial.durationSeconds}' : '',
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _model.dispose();
    _aspect.dispose();
    _resolution.dispose();
    _duration.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottom + 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.existing == null
                  ? l10n.mediaAddProvider
                  : l10n.mediaGenerationTitle,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: AppFontWeights.semibold,
              ),
            ),
            const SizedBox(height: 12),
            _field(l10n.mediaProviderName, _name),
            _typeField(l10n),
            _field(l10n.mediaProviderBaseUrl, _baseUrl, hint: _baseUrlHint()),
            _field(
              l10n.mediaProviderApiKey,
              _apiKey,
              obscure: !_showKey,
              suffix: IconButton(
                icon: Icon(_showKey ? Lucide.EyeOff : Lucide.Eye, size: 18),
                onPressed: () => setState(() => _showKey = !_showKey),
              ),
            ),
            _field(l10n.mediaProviderModel, _model, hint: _modelHint()),
            _field(l10n.mediaProviderAspectRatio, _aspect, hint: _aspectHint()),
            _field(
              l10n.mediaProviderResolution,
              _resolution,
              hint: _resolutionHint(),
            ),
            if (widget.kind != MediaKind.image)
              _field(
                l10n.mediaProviderDuration,
                _duration,
                keyboard: TextInputType.number,
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.mediaProviderEnabled),
              value: _enabled,
              onChanged: (value) => setState(() => _enabled = value),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: TextStyle(color: cs.error, fontSize: 12),
                ),
              ),
            Row(
              children: [
                if (widget.existing != null)
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(
                      MediaProviderOptions(
                        id: '__delete__${widget.existing!.id}',
                        name: '',
                        kind: widget.kind,
                        type: '',
                        baseUrl: '',
                        apiKey: '',
                        model: '',
                      ),
                    ),
                    child: Text(
                      l10n.mediaProviderDelete,
                      style: TextStyle(color: cs.error),
                    ),
                  ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.mediaCancel),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _save, child: Text(l10n.mediaSave)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String? hint,
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboard,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          hintMaxLines: 2,
          suffixIcon: suffix,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }

  Widget _typeField(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DropdownButtonFormField<String>(
        initialValue: _type,
        decoration: InputDecoration(
          labelText: l10n.mediaProviderType,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        items: [
          for (final type in _types)
            DropdownMenuItem(value: type, child: Text(type)),
        ],
        onChanged: (value) {
          if (value != null) setState(() => _type = value);
        },
      ),
    );
  }

  String _baseUrlHint() => switch (_type) {
    'openai' => 'https://api.openai.com/v1',
    'aliyun' => 'https://dashscope.aliyuncs.com/api/v1',
    'vllmomni' => 'https://omni-host/v1',
    'minimax' => 'https://api.minimaxi.com/v1',
    'yue2' => 'https://music-host/v1',
    _ => '',
  };

  String _modelHint() => switch (_type) {
    'openai' => 'gpt-image-1',
    'aliyun' => 'wan2.5-t2i-preview',
    'vllmomni' => 'MiniMax-H3',
    'minimax' => 'MiniMax-Hailuo-02',
    'yue2' => 'yue2',
    _ => '',
  };

  String _aspectHint() => switch (widget.kind) {
    MediaKind.image => '1:1',
    MediaKind.video => '16:9',
    MediaKind.music => '',
  };

  String _resolutionHint() => switch (widget.kind) {
    MediaKind.image => '1024x1024',
    MediaKind.video => '768P',
    MediaKind.music => '',
  };

  void _save() {
    final l10n = AppLocalizations.of(context)!;
    final baseUrl = _baseUrl.text.trim();
    final apiKey = _apiKey.text.trim();
    final model = _model.text.trim();
    if (baseUrl.isEmpty || apiKey.isEmpty || model.isEmpty) {
      setState(() => _error = l10n.mediaValidationRequired);
      return;
    }
    final duration = int.tryParse(_duration.text.trim()) ?? 0;
    Navigator.of(context).pop(
      _initial.copyWith(
        name: _name.text.trim(),
        type: _type,
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        aspectRatio: _aspect.text.trim().isEmpty ? '1:1' : _aspect.text.trim(),
        resolution: _resolution.text.trim(),
        durationSeconds: duration,
        enabled: _enabled,
      ),
    );
  }
}

IconData _iconFor(MediaKind kind) => switch (kind) {
  MediaKind.image => Lucide.Image,
  MediaKind.video => Lucide.FileVideo,
  MediaKind.music => Lucide.AudioLines,
};
