import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/features/chat/widgets/media_tool_content.dart';
import 'package:Kelivo/l10n/app_localizations.dart';

Widget _wrap(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

MediaOutput _output(String path, MediaKind kind) => MediaOutput(
  path: path,
  mime: switch (kind) {
    MediaKind.image => 'image/png',
    MediaKind.video => 'video/mp4',
    MediaKind.music => 'audio/mpeg',
  },
  kind: kind,
  durationMs: kind == MediaKind.image ? null : 30000,
);

MediaResult _result({
  required String status,
  List<MediaOutput> outputs = const [],
  String? error,
  String? stage,
}) => MediaResult(
  status: status,
  kind: MediaKind.image,
  providerName: 'Provider',
  providerType: 'openai',
  model: 'model',
  outputs: outputs,
  error: error,
  stage: stage,
);

const _pngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  late Directory tempDir;
  late String pngPath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('media_widget_test');
    pngPath = '${tempDir.path}/out.png';
    File(pngPath).writeAsBytesSync(base64Decode(_pngB64));
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('failed results show the error, not a broken card', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        MediaToolContent(
          result: _result(status: 'failed', error: 'quota exceeded'),
        ),
      ),
    );

    expect(find.text('Generation failed'), findsOneWidget);
    expect(find.textContaining('quota exceeded'), findsOneWidget);
  });

  testWidgets('running results say the server is still working', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        MediaToolContent(
          result: _result(status: 'running', stage: '120s elapsed'),
        ),
      ),
    );

    expect(find.text('Still generating'), findsOneWidget);
    expect(find.textContaining('120s elapsed'), findsOneWidget);
  });

  testWidgets('hidden-image preference replaces the preview with a note', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        MediaToolContent(
          result: _result(
            status: 'succeeded',
            outputs: [_output(pngPath, MediaKind.image)],
          ),
          hideImages: true,
        ),
      ),
    );

    expect(find.byType(Image), findsNothing);
    expect(
      find.textContaining('tool-result images are hidden'),
      findsOneWidget,
    );
  });

  testWidgets('missing files are reported instead of rendering empty tiles', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        MediaToolContent(
          result: _result(
            status: 'succeeded',
            outputs: [
              _output('/nonexistent/clip.mp4', MediaKind.video),
              _output('/nonexistent/song.mp3', MediaKind.music),
            ],
          ),
        ),
      ),
    );

    expect(find.textContaining('no longer available'), findsNWidgets(2));
  });

  testWidgets('a truncated track is labelled', (tester) async {
    await tester.pumpWidget(
      _wrap(
        MediaToolContent(
          result: _result(status: 'succeeded', stage: 'truncated'),
        ),
      ),
    );

    expect(find.textContaining('cut this track short'), findsOneWidget);
  });
}
