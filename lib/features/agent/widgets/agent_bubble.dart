import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_font_weights.dart';
import '../services/agent_turn.dart';

/// One agent exchange: the user transcript bubble above, the reply below.
class AgentBubble extends StatelessWidget {
  const AgentBubble({super.key, required this.turn, this.showUser = true});

  final AgentTurn turn;
  final bool showUser;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final card = Theme.of(context).cardColor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showUser) ...[
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 300),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                turn.user,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.35,
                  color: cs.onSurface.withValues(alpha: 0.9),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: card,
              borderRadius: BorderRadius.circular(14),
            ),
            child: switch (turn) {
              AgentTurn(failed: true) => Text(
                turn.error ?? '',
                style: TextStyle(fontSize: 13.5, color: cs.error),
              ),
              AgentTurn(reply: '') => Row(
                mainAxisSize: MainAxisSize.min,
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
                    l10n.agentPageThinking,
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
              _ => Text(
                turn.reply,
                style: TextStyle(
                  fontSize: 16.5,
                  height: 1.35,
                  fontWeight: AppFontWeights.medium,
                ),
              ),
            },
          ),
        ),
      ],
    );
  }
}
