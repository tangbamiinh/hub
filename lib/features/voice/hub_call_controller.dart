import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../../core/models/assistant.dart';
import '../../core/models/chat_input_data.dart';
import '../../core/models/conversation.dart';
import '../home/controllers/chat_actions.dart';
import 'hub_voice_api.dart';
import 'spoken_text.dart';

enum HubCallPhase { connecting, listening, thinking, speaking, ended, failed }

/// One live call with the assistant that owns [conversation].
///
/// The model is not here. Every turn goes through `ChatActions.sendMessage`, which is the same
/// pipeline the keyboard uses: same provider, same key, same tools, same persistence. What this
/// class adds is the microphone and the ear -- it hands the recognized question to that pipeline and
/// streams the answer back, sentence by sentence, so the caller hears the reply while it is still
/// being written. The transcript is a side effect of having made a real turn, not a parallel log.
class HubCallController extends ChangeNotifier {
  HubCallController({
    required this.api,
    required this.chatActions,
    required this.conversation,
    this.assistant,
    this.topic = 'hub.voice',
  });

  final HubVoiceApi api;
  final ChatActions chatActions;
  final Conversation conversation;
  final Assistant? assistant;
  final String topic;

  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  HubCallTicketState _ticket = const HubCallTicketState();
  HubCallPhase _phase = HubCallPhase.connecting;
  String _error = '';
  String _heard = '';
  String _replyTail = '';
  bool _muted = false;
  final DateTime _startedAt = DateTime.now();

  /// Turn bookkeeping: at most one turn is open at a time, and the id comes from the worker.
  String? _openTurn;
  String? _turnMessageId;

  /// Turn ids that have already been answered.
  ///
  /// A set, not a bool: `turn.start` and `asr.final` both arrive for the same turn, and the *next*
  /// turn is a different id. A single "done" flag would answer the first question of a call and
  /// then ignore every question after it -- which looks exactly like a dead microphone.
  final Set<String> _finishedTurns = <String>{};
  bool _disposed = false;
  Timer? _ticker;

  HubCallPhase get phase => _phase;
  String get error => _error;
  String get heard => _heard;
  String get replyTail => _replyTail;
  bool get muted => _muted;
  String get roomName => _ticket.room;
  double get micLevel => _room?.localParticipant?.audioLevel ?? 0;
  Duration get elapsed => DateTime.now().difference(_startedAt);
  bool get isLive =>
      _phase == HubCallPhase.listening ||
      _phase == HubCallPhase.thinking ||
      _phase == HubCallPhase.speaking;

  Future<void> start() async {
    try {
      _ticket = HubCallTicketState(
        room: 'hub-${_sane(conversation.id)}-${_rand()}',
        identity: 'hub-${_rand()}',
      );
      final ticket = await api.mint(room: _ticket.room, identity: _ticket.identity);
      _ticket = HubCallTicketState(room: ticket.room, identity: ticket.identity);
      debugPrint('[hub-call] ticket ok room=${ticket.room}');

      final room = lk.Room(
        roomOptions: const lk.RoomOptions(
          adaptiveStream: true,
          dynacast: true,
          // A call is one person talking; a wideband mono stream is the whole payload.
          defaultAudioPublishOptions: lk.AudioPublishOptions(dtx: true, red: true),
        ),
      );
      _room = room;
      room.addListener(_onRoomChanged);
      _events = room.createListener()..on<lk.DataReceivedEvent>((event) {
        if (event.topic != topic) return;
        _onMessage(event.data);
      });

      await room.connect(ticket.url, ticket.token);
      await room.localParticipant?.setMicrophoneEnabled(true);
      _phase = HubCallPhase.listening;
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_disposed) notifyListeners();
      });
      _notify();
    } catch (e) {
      debugPrint('[hub-call] start failed: $e');
      _fail(e);
    }
  }

  void _onRoomChanged() {
    if (_disposed) return;
    final room = _room;
    if (room == null) return;
    if (room.connectionState == lk.ConnectionState.disconnected && isLive) {
      _phase = HubCallPhase.ended;
    }
    _notify();
  }

  /// The worker's protocol. Unknown `v` or `type` is dropped: a client one version ahead must lose
  /// a field, never a call.
  void _onMessage(List<int> bytes) {
    final Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['v'] != 1) return;
      msg = decoded;
    } catch (_) {
      return;
    }
    final type = msg['type'] as String?;
    final turnId = msg['turn_id'] as String? ?? '';
    switch (type) {
      case 'asr.interim':
        _heard = (msg['text'] as String? ?? '').trim();
        _notify();
      case 'asr.final':
        _heard = (msg['text'] as String? ?? '').trim();
        _notify();
        // `turn.start` is the authoritative trigger; this one only renders the transcript. Both
        // fire for the same id, so the guard in _beginTurn is what keeps one turn from running twice.
        _beginTurn(turnId, _heard);
      case 'turn.start':
        _beginTurn(turnId, (msg['text'] as String? ?? '').trim());
      case 'turn.cancelled':
        // Barge-in: the worker stopped speaking, so generation must stop too. Keeping it running
        // spends tokens on an answer nobody will hear and leaves the transcript disagreeing with
        // the call.
        if (turnId == _openTurn) {
          _rememberFinished(turnId);
          final messageId = _turnMessageId;
          _turnMessageId = null;
          unawaited(chatActions.cancelStreaming(conversation));
          if (messageId != null) chatActions.dropTextDeltaSink(messageId);
          _phase = HubCallPhase.listening;
          _notify();
        }
      case 'tts.started':
        _phase = HubCallPhase.speaking;
        _notify();
      case 'tts.done':
        if (_phase == HubCallPhase.speaking) _phase = HubCallPhase.listening;
        _notify();
    }
  }

  void _beginTurn(String turnId, String question) {
    if (turnId.isEmpty || _finishedTurns.contains(turnId) || _openTurn == turnId) {
      return;
    }
    if (_openTurn != null) return; // one turn at a time; a second start is a protocol race
    if (question.isEmpty) return;
    _openTurn = turnId;
    _replyTail = '';
    _phase = HubCallPhase.thinking;
    debugPrint('[hub-call] turn $turnId: $question');
    _notify();
    unawaited(_runTurn(turnId, question));
  }

  Future<void> _runTurn(String turnId, String question) async {
    final spoken = SpokenTextBuffer();
    var sentAny = false;
    // `sendMessage` returns as soon as the stream is wired up, not when the model is done. The
    // end of the answer arrives through onTextDone; publishing reply.end before that tells the
    // relay the turn is over while the model is still writing, and the caller hears silence.
    final done = Completer<void>();
    void markDone() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> push(String text) async {
      if (text.isEmpty) return;
      sentAny = true;
      _replyTail = text;
      await _publish({'type': 'reply.delta', 'turn_id': turnId, 'text': text});
    }

    void onDelta(String delta) {
      if (!identical(_openTurn, turnId)) return;
      if (spoken.exhausted) return;
      final speakable = spoken.add(delta);
      if (speakable.isNotEmpty) unawaited(push(speakable));
    }

    try {
      var result = await chatActions.sendMessage(
        input: ChatInputData(text: question),
        conversation: conversation,
        assistantOverride: assistant,
        onTextDelta: onDelta,
        onTextDone: markDone,
      );
      if (!identical(_openTurn, turnId)) return;
      debugPrint(
        '[hub-call] turn $turnId -> success=${result.success} '
        'err=${result.errorMessage} msg=${result.assistantMessage?.id}',
      );
      // A queue left over from a previous turn must not swallow this question. The app refuses a
      // second send while one is streaming, so the honest move is to stop the stale one and retry.
      if (!result.success && result.errorMessage == 'in_flight') {
        await chatActions.cancelStreaming(conversation);
        result = await chatActions.sendMessage(
          input: ChatInputData(text: question),
          conversation: conversation,
          assistantOverride: assistant,
          onTextDelta: onDelta,
          onTextDone: markDone,
        );
        if (!identical(_openTurn, turnId)) return;
        debugPrint('[hub-call] turn $turnId retried after cancel -> ${result.success}');
      }
      _turnMessageId = result.assistantMessage?.id;
      if (!result.success) {
        // Surfaced on the call screen as well as spoken: a silent call whose transcript shows
        // nothing is indistinguishable from a dead microphone, and the code is what makes the
        // difference diagnosable from a screenshot.
        _error = 'model: ${result.errorMessage ?? 'unknown'}';
        await push('I could not answer that one.');
      } else {
        await done.future.timeout(const Duration(seconds: 120), onTimeout: () {});
        if (!identical(_openTurn, turnId)) return;
        final rest = spoken.finish();
        if (rest.isNotEmpty) await push(rest);
      }
      await _publish({'type': 'reply.end', 'turn_id': turnId});
      _rememberFinished(turnId);
      if (!sentAny) {
        // Nothing was said: do not leave the caller in silence waiting for a voice that never comes.
        _phase = HubCallPhase.listening;
      }
      _notify();
    } catch (e) {
      if (!identical(_openTurn, turnId)) return;
      await _publish({'type': 'reply.end', 'turn_id': turnId});
      _rememberFinished(turnId);
      debugPrint('[hub-call] turn $turnId failed: $e');
      _error = '$e';
      _phase = HubCallPhase.listening;
      _notify();
    }
  }

  /// Close the open turn and remember it, so a replayed `turn.start` cannot answer it twice.
  void _rememberFinished(String turnId) {
    _finishedTurns.add(turnId);
    if (_finishedTurns.length > 32) _finishedTurns.remove(_finishedTurns.first);
    if (_openTurn == turnId) _openTurn = null;
  }

  Future<void> _publish(Map<String, Object?> payload) async {
    final room = _room;
    if (room == null || !isLive) return;
    payload['v'] = 1;
    try {
      await room.localParticipant?.publishData(
        utf8.encode(jsonEncode(payload)),
        reliable: true,
        topic: topic,
      );
    } catch (e) {
      _error = 'publish failed: $e';
      _notify();
    }
  }

  Future<void> toggleMute() async {
    final room = _room;
    if (room == null) return;
    _muted = !_muted;
    await room.localParticipant?.setMicrophoneEnabled(!_muted);
    _notify();
  }

  Future<void> hangUp() async {
    // Nothing here may block the hang-up. Every step below talks to the network (publish, then
    // disconnect), and a socket that has gone quiet turns any unprotected await into a button that
    // does nothing when pressed -- which is exactly how a dead call feels.
    final turn = _openTurn;
    final messageId = _turnMessageId;
    _turnMessageId = null;
    _openTurn = null;
    _ticker?.cancel();
    _ticker = null;
    _events?.dispose();
    _events = null;
    final room = _room;
    _room = null;
    _phase = HubCallPhase.ended;
    _notify();
    if (messageId != null) chatActions.dropTextDeltaSink(messageId);
    if (turn != null) {
      try {
        await _publish({
          'type': 'reply.cancel',
          'turn_id': turn,
        }).timeout(const Duration(milliseconds: 700));
      } catch (_) {}
      unawaited(chatActions.cancelStreaming(conversation));
    }
    try {
      await room?.disconnect().timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await room?.dispose();
    } catch (_) {}
  }

  void _fail(Object e) {
    _error = '$e';
    _phase = HubCallPhase.failed;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String _sane(String id) {
    final clean = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    if (clean.isEmpty) return 'call';
    return clean.length <= 24 ? clean : clean.substring(0, 24);
  }

  static String _rand() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final r = Random.secure();
    return List.generate(6, (_) => chars[r.nextInt(chars.length)]).join();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    final room = _room;
    _room = null;
    if (room != null) {
      room.removeListener(_onRoomChanged);
      unawaited(room.disconnect());
      unawaited(room.dispose());
    }
    super.dispose();
  }
}

class HubCallTicketState {
  const HubCallTicketState({this.room = '', this.identity = ''});

  final String room;
  final String identity;
}
