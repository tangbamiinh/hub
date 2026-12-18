import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/services/device/shizuku_bridge.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_settings_rows.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../../../shared/widgets/section_card.dart';

/// Shizuku status, permission grant and a one-command diagnostic.
///
/// See docs/shizuku-bridge.md. Status refreshes on open and when the app
/// returns to the foreground, so a grant made in the Shizuku dialog shows up
/// without a manual reload.
class ShizukuSettingsPage extends StatefulWidget {
  const ShizukuSettingsPage({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(builder: (_) => const ShizukuSettingsPage()),
    );
  }

  @override
  State<ShizukuSettingsPage> createState() => _ShizukuSettingsPageState();
}

class _ShizukuSettingsPageState extends State<ShizukuSettingsPage>
    with WidgetsBindingObserver {
  ShizukuStatus _status = ShizukuStatus.unavailable;
  bool _loading = true;
  bool _busy = false;
  String? _diagnostics;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    final request = ++_request;
    final status = await ShizukuBridge.instance.status();
    if (!mounted || request != _request) return;
    setState(() {
      _status = status;
      _loading = false;
    });
  }

  Future<void> _grant() async {
    if (_busy) return;
    setState(() => _busy = true);
    // The Shizuku dialog is the only way to grant; the user taps it there.
    await ShizukuBridge.instance.requestPermission();
    await _refresh();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _runTest() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _diagnostics = null;
    });
    final result = await ShizukuBridge.instance.exec('id');
    if (!mounted) return;
    final stderr = result.stderr.trim();
    setState(() {
      _busy = false;
      _diagnostics = result.error != null
          ? result.error!
          : 'exit ${result.exitCode}\n${result.stdout.trim()}'
                '${stderr.isEmpty ? '' : '\n$stderr'}';
    });
  }

  @override
  Widget build(BuildContext context) => ShizukuSettingsView(
    status: _status,
    loading: _loading,
    busy: _busy,
    diagnostics: _diagnostics,
    onRefresh: () => unawaited(_refresh()),
    onGrant: () => unawaited(_grant()),
    onRunTest: () => unawaited(_runTest()),
  );
}

class ShizukuSettingsView extends StatelessWidget {
  const ShizukuSettingsView({
    super.key,
    required this.status,
    required this.loading,
    required this.busy,
    required this.diagnostics,
    required this.onRefresh,
    required this.onGrant,
    required this.onRunTest,
  });

  final ShizukuStatus status;
  final bool loading;
  final bool busy;
  final String? diagnostics;
  final VoidCallback onRefresh;
  final VoidCallback onGrant;
  final VoidCallback onRunTest;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final summary = !status.installed
        ? l10n.shizukuSummaryNotInstalled
        : !status.running
        ? l10n.shizukuSummaryNotRunning
        : status.permission == ShizukuPermission.granted
        ? l10n.shizukuSummaryReady
        : l10n.shizukuSummaryPermissionNeeded;
    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        title: Text(l10n.assistantEditLocalToolDeviceShellTitle),
        leading: IosIconButton(
          icon: LucideIcons.arrowLeft,
          color: cs.onSurface,
          size: 22,
          minSize: 44,
          semanticLabel: l10n.settingsPageBackButton,
          tooltip: l10n.settingsPageBackButton,
          onTap: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          IosIconButton(
            icon: LucideIcons.refreshCw,
            color: cs.onSurface,
            size: 22,
            minSize: 44,
            semanticLabel: l10n.phoneControlRefresh,
            tooltip: l10n.phoneControlRefresh,
            onTap: onRefresh,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else ...[
                  SectionCard(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          summary,
                          style: TextStyle(
                            color: cs.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (status.running &&
                      status.permission != ShizukuPermission.granted) ...[
                    const SizedBox(height: 16),
                    SectionCard(
                      children: [
                        IosNavRow(
                          icon: LucideIcons.shieldCheck,
                          label: l10n.shizukuGrantButton,
                          onTap: busy ? null : onGrant,
                        ),
                      ],
                    ),
                  ],
                  if (status.ready) ...[
                    const SizedBox(height: 16),
                    SectionCard(
                      children: [
                        IosNavRow(
                          icon: LucideIcons.terminal,
                          label: l10n.shizukuRunTestButton,
                          onTap: busy ? null : onRunTest,
                        ),
                      ],
                    ),
                  ],
                  if (diagnostics != null) ...[
                    const SizedBox(height: 16),
                    SectionCard(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.shizukuDiagnosticsTitle,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                diagnostics!,
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontFamily: 'monospace',
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
