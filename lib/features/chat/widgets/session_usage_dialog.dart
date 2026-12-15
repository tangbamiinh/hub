import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../core/database/usage_ledger_repository.dart';
import '../../../core/providers/settings_provider.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../core/services/usage/usage_recorder.dart';
import '../../../core/utils/model_cost.dart';
import '../../../icons/lucide_adapter.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/ios_tactile.dart';
import '../../../theme/app_font_weights.dart';
import '../../../theme/app_semantic_colors.dart';
import 'context_dialog.dart';

/// Opens the totals of every request the conversation has spent so far.
Future<void> showSessionUsageDialog(
  BuildContext context, {
  required String conversationId,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => SessionUsageDialog(conversationId: conversationId),
  );
}

/// Footer metadata button for [SessionUsageDialog].
class SessionUsageButton extends StatelessWidget {
  const SessionUsageButton({
    super.key,
    required this.conversationId,
    this.size = 16,
    this.padding = const EdgeInsets.all(4),
    this.color,
  });

  final String conversationId;
  final double size;
  final EdgeInsets padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return IosIconButton(
      size: size,
      padding: padding,
      icon: Lucide.ChartColumnBig,
      color:
          color ??
          Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.9),
      tooltip: l10n.tokenUsageDetails,
      semanticLabel: l10n.tokenUsageDetails,
      onTap: () =>
          showSessionUsageDialog(context, conversationId: conversationId),
    );
  }
}

class SessionUsageDialog extends StatefulWidget {
  const SessionUsageDialog({super.key, required this.conversationId});

  final String conversationId;

  @override
  State<SessionUsageDialog> createState() => _SessionUsageDialogState();
}

class _SessionUsageDialogState extends State<SessionUsageDialog> {
  late Future<ConversationUsageTotals> _totals;

  @override
  void initState() {
    super.initState();
    // A reply can finish just before its batch reaches the ledger.
    UsageRecorder.instance.revision.addListener(_reload);
    _totals = _load(flush: true);
  }

  @override
  void dispose() {
    UsageRecorder.instance.revision.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _totals = _load(flush: false);
    });
  }

  Future<ConversationUsageTotals> _load({required bool flush}) async {
    final chat = context.read<ChatService>();
    final settings = context.read<SettingsProvider>();
    final id = widget.conversationId;
    // Temporary chats keep no ledger link; their messages still hold usage.
    if (chat.isTemporaryConversation(id)) return _cachedTotals(chat, id);
    final recorder = UsageRecorder.instance;
    if (flush && recorder.isAttached) await recorder.flush();
    final ledger = await chat.usageLedger();
    await ledger.priceBackfillOnce(settings.usagePriceFor);
    return ledger.conversationUsage(id, settings.usageCurrency);
  }

  ConversationUsageTotals _cachedTotals(ChatService chat, String id) {
    var requests = 0;
    var input = 0;
    var output = 0;
    var cacheRead = 0;
    var cacheWrite = 0;
    var reasoning = 0;
    for (final message in chat.getMessages(id)) {
      final usage = message.tokenUsage;
      if (message.role != 'assistant' || !usage.hasReportedTokens) continue;
      requests += message.requestCount ?? 1;
      input += usage.promptTokens;
      output += usage.completionTokens;
      cacheRead += usage.cachedTokens;
      cacheWrite += usage.cacheWriteTokens;
      reasoning += usage.reasoningTokens;
    }
    return ConversationUsageTotals(
      requests: requests,
      estimatedRequests: 0,
      inputTokens: input,
      outputTokens: output,
      cacheReadTokens: cacheRead,
      cacheWriteTokens: cacheWrite,
      reasoningTokens: reasoning,
      costMicros: null,
      partial: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final settings = context.watch<SettingsProvider>();
    return ContextDialog(
      maxWidth: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Lucide.ChartColumnBig, size: 20, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.tokenUsageDetails,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: AppFontWeights.emphasis,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: FutureBuilder<ConversationUsageTotals>(
                future: _totals,
                builder: (context, snapshot) {
                  final totals = snapshot.data;
                  if (totals == null) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    );
                  }
                  return _body(context, totals, settings);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    ConversationUsageTotals totals,
    SettingsProvider settings,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final number = NumberFormat.decimalPattern(l10n.localeName);
    if (totals.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            l10n.contextUsageStateNone,
            style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    final cost = totals.costMicros;
    final costText = cost == null
        ? '—'
        : formatModelCost(
            ModelCost(
              amount: cost / 1000000,
              currency: settings.usageCurrency.display,
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: context.appColors.surfaceFill,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: [
              _UsageRow(
                label: l10n.tokenUsageTotalItem,
                value: number.format(totals.totalTokens),
                heading: true,
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: .35),
              ),
              _UsageRow(
                label: l10n.statsPageRequestsColumn,
                value: number.format(totals.requests),
              ),
              _UsageRow(
                label: l10n.statsPageInputColumn,
                value: number.format(totals.inputTokens),
              ),
              if (totals.cacheReadTokens > 0)
                _UsageRow(
                  label: l10n.statsPageCacheRead,
                  value: number.format(totals.cacheReadTokens),
                  indented: true,
                ),
              if (totals.cacheWriteTokens > 0)
                _UsageRow(
                  label: l10n.statsPageCacheWrite,
                  value: number.format(totals.cacheWriteTokens),
                  indented: true,
                ),
              _UsageRow(
                label: l10n.statsPageOutputColumn,
                value: number.format(totals.outputTokens),
              ),
              if (totals.reasoningTokens > 0)
                _UsageRow(
                  label: l10n.statsPageReasoning,
                  value: number.format(totals.reasoningTokens),
                  indented: true,
                ),
              if (settings.showConversationCost) ...[
                Divider(
                  height: 1,
                  thickness: 1,
                  color: cs.outlineVariant.withValues(alpha: .35),
                ),
                _UsageRow(
                  label: totals.partial
                      ? l10n.tokenUsagePricedConversationCost
                      : l10n.statsPageCostColumn,
                  value: costText,
                  heading: true,
                ),
              ],
            ],
          ),
        ),
        if (totals.estimatedRequests > 0) ...[
          const SizedBox(height: 8),
          Text(
            l10n.statsPageEstimatedHint,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

class _UsageRow extends StatelessWidget {
  const _UsageRow({
    required this.label,
    required this.value,
    this.heading = false,
    this.indented = false,
  });

  final String label;
  final String value;
  final bool heading;
  final bool indented;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final weight = heading
        ? AppFontWeights.emphasis
        : indented
        ? AppFontWeights.regular
        : AppFontWeights.medium;
    final color = indented
        ? cs.onSurface.withValues(alpha: .64)
        : cs.onSurface.withValues(alpha: heading ? 1 : .82);
    final size = indented ? 12.0 : 13.0;
    final style = TextStyle(
      fontSize: size,
      fontWeight: weight,
      color: color,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: EdgeInsets.only(
        left: indented ? 12 : 0,
        top: indented ? 2 : 6,
        bottom: indented ? 2 : 6,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(label, style: style)),
          const SizedBox(width: 12),
          Text(value, style: style),
        ],
      ),
    );
  }
}
