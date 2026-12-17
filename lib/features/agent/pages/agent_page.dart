import 'dart:async';

import 'package:flutter/material.dart';

import '../../../icons/lucide_adapter.dart' as lucide;
import '../../../shared/widgets/ios_tactile.dart';
import '../services/agent_settings.dart';

/// Personal voice agent: speak, get a spoken answer.
///
/// M0 scaffold: the page loads its own settings and shows where the voice loop
/// will live. The microphone, ASR, LLM and TTS pipeline arrive in M1/M2.
class AgentPage extends StatefulWidget {
  const AgentPage({super.key});

  @override
  State<AgentPage> createState() => _AgentPageState();
}

class _AgentPageState extends State<AgentPage> {
  AgentSettings _settings = AgentSettings();

  @override
  void initState() {
    super.initState();
    unawaited(_loadSettings());
  }

  Future<void> _loadSettings() async {
    final settings = await AgentSettings.load();
    if (!mounted) return;
    setState(() => _settings = settings);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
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
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                lucide.Lucide.Bot,
                size: 40,
                color: cs.onSurface.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 16),
              Text(
                'Voice agent scaffold',
                style: TextStyle(
                  fontSize: 16,
                  color: cs.onSurface.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _settings.speakReplies
                    ? 'Spoken replies are on.'
                    : 'Spoken replies are off.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: cs.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
