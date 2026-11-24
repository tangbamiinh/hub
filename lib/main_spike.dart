// Throwaway LiveKit probe. Build with:
//   flutter build apk --release --target lib/main_spike.dart \
//     --dart-define=LK_URL=wss://livekit.knowfuse.com --dart-define=LK_TOKEN=<jwt>
// Purpose: prove the phone can join the SFU and carry real mic audio. Not shipped.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

const _url = String.fromEnvironment('LK_URL');
const _token = String.fromEnvironment('LK_TOKEN');

void main() => runApp(const SpikeApp());

class SpikeApp extends StatelessWidget {
  const SpikeApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: const SpikePage(),
    debugShowCheckedModeBanner: false,
  );
}

class SpikePage extends StatefulWidget {
  const SpikePage({super.key});

  @override
  State<SpikePage> createState() => _SpikePageState();
}

class _SpikePageState extends State<SpikePage> {
  final lk.Room _room = lk.Room(
    roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true),
  );
  final FlutterTts _tts = FlutterTts();
  String _status = 'idle';
  double _level = 0;
  int _remotes = 0;
  int _speaks = 0;

  @override
  void initState() {
    super.initState();
    _room.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      _level = _room.localParticipant?.audioLevel ?? 0;
      _remotes = _room.remoteParticipants.length;
    });
  }

  Future<void> _run() async {
    if (_url.isEmpty || _token.isEmpty) {
      setState(() => _status = 'missing defines');
      return;
    }
    try {
      setState(() => _status = 'connecting');
      await _room.connect(_url, _token);
      setState(() => _status = 'connected: ${_room.name}');
      await _room.localParticipant?.setMicrophoneEnabled(true);
      setState(() => _status = 'mic published');
      await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.45);
      await _tts.setVolume(1.0);
      for (var i = 0; i < 12; i++) {
        await _tts.speak('one two three four five six seven eight nine ten');
        if (!mounted) return;
        setState(() {
          _speaks = i + 1;
          _status = 'speaking #$_speaks';
        });
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;
      setState(() => _status = 'done speaking');
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = 'ERROR $e');
    }
  }

  @override
  void dispose() {
    _room.removeListener(_changed);
    _tts.stop();
    _room.disconnect();
    _room.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('LiveKit spike')),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(_status, style: const TextStyle(fontSize: 18)),
          const SizedBox(height: 16),
          Text('remotes: $_remotes'),
          Text('mic level: ${_level.toStringAsFixed(3)}'),
          Text('speaks: $_speaks'),
          const SizedBox(height: 16),
          LinearProgressIndicator(value: _level.clamp(0, 1).toDouble()),
        ],
      ),
    ),
  );
}
