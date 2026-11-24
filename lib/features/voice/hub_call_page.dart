import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/assistant.dart';
import '../../core/models/conversation.dart';
import '../home/controllers/chat_actions.dart';
import '../home/widgets/assistant_avatar.dart';
import 'hub_call_controller.dart';
import 'hub_voice_api.dart';

/// The call screen: one assistant, one conversation, no text box.
///
/// It is a full-screen route rather than a panel inside the chat because a call owns the
/// microphone, the audio session and the back gesture. The transcript it produces is the
/// conversation's own, so leaving this screen is not losing anything -- scrolling up shows the same
/// turns the keyboard would have written.
class HubCallPage extends StatefulWidget {
  const HubCallPage({
    super.key,
    required this.api,
    required this.chatActions,
    required this.conversation,
    this.assistant,
  });

  final HubVoiceApi api;
  final ChatActions chatActions;
  final Conversation conversation;
  final Assistant? assistant;

  @override
  State<HubCallPage> createState() => _HubCallPageState();
}

class _HubCallPageState extends State<HubCallPage> {
  late final HubCallController _call;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _call = HubCallController(
      api: widget.api,
      chatActions: widget.chatActions,
      conversation: widget.conversation,
      assistant: widget.assistant,
    )..addListener(_onCallChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_call.start());
    });
  }

  void _onCallChanged() {
    if (!mounted) return;
    setState(() {});
    if (_call.phase == HubCallPhase.failed && !_closing) {
      // A failed call has no conversation to come back to: drop the route so the caller is not
      // staring at a dead screen wondering whether to press anything.
      _closing = true;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_call.error.isEmpty ? 'Call failed' : _call.error)),
      );
    }
  }

  Future<void> _hangUp() async {
    if (_closing) return;
    _closing = true;
    // `pop()`, not `maybePop()`: this route sits inside a PopScope(canPop: false) so the system
    // back gesture can be intercepted, and maybePop consults that veto -- it would return without
    // popping and call onPopInvoked again, which is why the End button did nothing at all.
    if (mounted) Navigator.of(context).pop();
    await _call.hangUp();
  }

  @override
  void dispose() {
    _call.removeListener(_onCallChanged);
    _call.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final assistantName = (widget.assistant?.name ?? 'Assistant').trim();
    final phase = _phaseLabel(_call.phase);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_hangUp());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF04292A),
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF00696B), Color(0xFF04292A)],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 28),
                AssistantAvatar(assistant: widget.assistant, fallbackName: assistantName, size: 96),
                const SizedBox(height: 18),
                Text(
                  assistantName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  phase,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.72),
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _duration(_call.elapsed),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 26),
                _LevelMeter(level: _call.micLevel, muted: _call.muted),
                const SizedBox(height: 26),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_call.heard.isNotEmpty)
                          Text(
                            _call.heard,
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.55),
                              fontSize: 15,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        if (_call.replyTail.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            _call.replyTail,
                            textAlign: TextAlign.center,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (_call.error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                    child: Text(
                      _call.error,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFFFFC9C9), fontSize: 12),
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _RoundButton(
                      icon: _call.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                      label: _call.muted ? 'Unmute' : 'Mute',
                      onTap: () => unawaited(_call.toggleMute()),
                    ),
                    const SizedBox(width: 44),
                    _RoundButton(
                      icon: Icons.call_end_rounded,
                      label: 'End',
                      danger: true,
                      onTap: () => unawaited(_hangUp()),
                    ),
                  ],
                ),
                const SizedBox(height: 34),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _phaseLabel(HubCallPhase phase) {
    switch (phase) {
      case HubCallPhase.connecting:
        return 'Connecting…';
      case HubCallPhase.listening:
        return 'Listening';
      case HubCallPhase.thinking:
        return 'Thinking…';
      case HubCallPhase.speaking:
        return 'Speaking';
      case HubCallPhase.ended:
        return 'Call ended';
      case HubCallPhase.failed:
        return 'Call failed';
    }
  }

  static String _duration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// The microphone, drawn. A call with no visible input is a call the user talks into twice.
class _LevelMeter extends StatelessWidget {
  const _LevelMeter({required this.level, required this.muted});

  final double level;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    const bars = 17;
    final norm = muted ? 0.0 : level.clamp(0.0, 1.0).toDouble();
    return SizedBox(
      height: 46,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: List.generate(bars, (i) {
          // A centre-weighted envelope: the middle bars move first, so a quiet syllable still
          // registers instead of the whole row sitting at the floor.
          final dist = (i - (bars - 1) / 2).abs() / ((bars - 1) / 2);
          final weight = math.cos(dist * math.pi / 2);
          final h = 4 + (40 * norm * weight);
          return Container(
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            width: 4,
            height: h.clamp(4.0, 44.0),
            decoration: BoxDecoration(
              color: muted
                  ? Colors.white.withValues(alpha: 0.18)
                  : const Color(0xFF4FD8D8).withValues(alpha: 0.30 + 0.70 * norm),
              borderRadius: BorderRadius.circular(2),
            ),
          );
        }),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger ? const Color(0xFFE5484D) : Colors.white.withValues(alpha: 0.14);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: bg,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: danger ? 68 : 58,
              height: danger ? 68 : 58,
              child: Icon(icon, color: Colors.white, size: danger ? 30 : 26),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 12),
        ),
      ],
    );
  }
}
