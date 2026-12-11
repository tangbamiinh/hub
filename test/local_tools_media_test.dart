import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/models/assistant.dart';
import 'package:Kelivo/features/home/services/local_tools_service.dart';

const _assistant = Assistant(
  id: 'media-assistant',
  name: 'Media',
  localToolIds: [LocalToolNames.generateImage, LocalToolNames.generateMusic],
);

void main() {
  group('media local tools', () {
    test('image and music are in the registry; video is no longer offered', () {
      // Video moved to the upstream creation stack (vllm_omni video adapter),
      // so the fork's chat tool is gone from the advertised set. Results
      // written by older builds still parse because `mediaGeneration` keeps
      // the name.
      expect(
        LocalToolNames.all,
        containsAll(<String>[
          LocalToolNames.generateImage,
          LocalToolNames.generateMusic,
        ]),
      );
      expect(LocalToolNames.all, isNot(contains(LocalToolNames.generateVideo)));

      for (final name in LocalToolNames.mediaGeneration) {
        final definition = LocalToolsService.definitionFor(name);
        expect(definition['type'], 'function');
        final function = definition['function'] as Map<String, dynamic>;
        expect(function['name'], name);
        expect(function['description'], isNotEmpty);
        final parameters = function['parameters'] as Map<String, dynamic>;
        expect(parameters['type'], 'object');
        expect(parameters['properties'], isNotEmpty);
      }
    });

    test('video is not offered to an assistant that did not enable it', () {
      final tools = LocalToolsService.buildToolDefinitions(
        assistant: _assistant,
        supportsTools: true,
      );
      final names = tools
          .map((tool) => (tool['function'] as Map<String, dynamic>)['name'])
          .toList();

      // `generate_image` belongs to upstream's creation stack and is only
      // advertised once an image model (reference limit) is configured, so an
      // assistant that merely enabled the toggle still gets music only.
      expect(names, isNot(contains(LocalToolNames.generateImage)));
      expect(names, contains(LocalToolNames.generateMusic));
      expect(names, isNot(contains(LocalToolNames.generateVideo)));

      final withImageModel = LocalToolsService.buildToolDefinitions(
        assistant: _assistant,
        supportsTools: true,
        imageReferenceLimit: 4,
      );
      final withImageNames = withImageModel
          .map((tool) => (tool['function'] as Map<String, dynamic>)['name'])
          .toList();
      expect(withImageNames, contains(LocalToolNames.generateImage));
      expect(withImageNames, isNot(contains(LocalToolNames.generateVideo)));
    });

    test('a disabled assistant never reaches the media runner', () async {
      var called = false;
      final result = await LocalToolsService.tryHandleToolCall(
        LocalToolNames.generateVideo,
        {'prompt': 'x'},
        _assistant,
        onRunMediaTool: (name, args) async {
          called = true;
          return '{}';
        },
      );

      expect(called, isFalse);
      expect(result, isNull);
    });

    test('the runner receives the tool name and arguments verbatim', () async {
      String? seenName;
      Map<String, dynamic>? seenArgs;
      final result = await LocalToolsService.tryHandleToolCall(
        LocalToolNames.generateImage,
        {'prompt': 'a red fox', 'aspect_ratio': '16:9'},
        _assistant,
        onRunMediaTool: (name, args) async {
          seenName = name;
          seenArgs = args;
          return jsonEncode({'status': 'succeeded', 'kind': 'image'});
        },
      );

      expect(seenName, LocalToolNames.generateImage);
      expect(seenArgs?['aspect_ratio'], '16:9');
      expect(jsonDecode(result!)['status'], 'succeeded');
    });

    test(
      'without a runner the tool fails honestly instead of hanging',
      () async {
        final result = await LocalToolsService.tryHandleToolCall(
          LocalToolNames.generateImage,
          {'prompt': 'x'},
          _assistant,
        );

        final decoded = jsonDecode(result!) as Map<String, dynamic>;
        expect(decoded['status'], 'failed');
        expect(decoded['error'], contains('not wired'));
      },
    );
  });
}
