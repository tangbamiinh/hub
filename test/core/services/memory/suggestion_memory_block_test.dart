import 'package:flutter_test/flutter_test.dart';

import 'package:Kelivo/core/database/chat_database_repository.dart';
import 'package:Kelivo/core/models/assistant.dart';
import 'package:Kelivo/core/models/memory_entry.dart';
import 'package:Kelivo/core/models/user_profile_field.dart';
import 'package:Kelivo/core/services/memory/memory_prompts.dart';
import 'package:Kelivo/core/services/memory/suggestion_memory_block.dart';

void main() {
  final now = DateTime(2026, 1, 2, 3, 4, 5);

  MemoryEntry entry(
    String id,
    String content, {
    MemoryType type = MemoryType.identity,
    MemoryScope scope = MemoryScope.global,
    DateTime? updatedAt,
  }) => MemoryEntry(
    id: id,
    scope: scope,
    assistantId: scope == MemoryScope.assistant ? 'assistant-1' : null,
    type: type,
    content: content,
    createdAt: updatedAt ?? now,
    updatedAt: updatedAt ?? now,
  );

  final profile = [
    UserProfileField(key: 'preferred_name', value: 'Minh', updatedAt: now),
  ];

  Future<String> read({
    List<MemoryEntry> memories = const [],
    required Assistant assistant,
    List<UserProfileField> profileFields = const [],
    int maxItems = suggestionMemoryMaxItems,
    int maxTokens = suggestionMemoryMaxTokens,
    int fallbackMaxItems = 10,
  }) => readSuggestionMemoryBlock(
    repository: _FakeRepository(profileFields, memories),
    assistant: assistant,
    lang: MemoryPromptLang.en,
    maxItems: maxItems,
    maxTokens: maxTokens,
    fallbackMaxItems: fallbackMaxItems,
  );

  group('readSuggestionMemoryBlock', () {
    test('sends the whole store while it fits the budget', () async {
      final block = await read(
        assistant: _assistant(useProfile: true),
        profileFields: profile,
        memories: [
          entry('a', 'Runs macOS with Homebrew.'),
          entry('b', 'Uses uv for Python, never pip.'),
          entry('c', 'Works on Kelivo, an AGPL Flutter client.'),
          entry('d', 'Ships to S3 plus CloudFront.', type: MemoryType.workflow),
        ],
      );

      expect(block, contains('<preferred_name>Minh</preferred_name>'));
      expect(block, contains('Uses uv for Python, never pip.'));
      expect(block, contains('Ships to S3 plus CloudFront.'));
      expect(block, contains('<user_memory type="workflow">'));
      expect(block, isNot(contains('mode="summary"')));
    });

    test('escapes markup in stored entries', () async {
      final block = await read(
        assistant: _assistant(useProfile: false),
        memories: [entry('a', 'Prefers <script> tags avoided & plain text.')],
      );

      expect(block, contains('&lt;script&gt;'));
      expect(block, contains('&amp;'));
      expect(block, isNot(contains('<script>')));
    });

    test('falls back to the chat caps when the store is over budget', () async {
      final memories = [
        for (var i = 0; i < 12; i++) entry('m$i', 'Entry number $i.'),
      ];
      final block = await read(
        assistant: _assistant(useProfile: false),
        memories: memories,
        maxTokens: 1,
        fallbackMaxItems: 3,
      );

      expect(block, contains('mode="summary"'));
      expect(block, contains('total="12" shown="3"'));
      expect(RegExp(r'^- ', multiLine: true).allMatches(block).length, 3);
    });

    test('an empty store produces no block at all', () async {
      expect(
        await read(assistant: _assistant(useProfile: true)),
        isEmpty,
        reason: 'no memories and a blank profile is the memory-free prompt',
      );
      expect(
        await read(
          assistant: _assistant(useProfile: true),
          profileFields: [
            UserProfileField(key: 'location', value: '  ', updatedAt: now),
          ],
        ),
        isEmpty,
      );
    });

    test('an assistant with memory off gets no block', () async {
      expect(
        await read(
          assistant: _assistant(useProfile: true, memory: false),
          profileFields: profile,
          memories: [entry('a', 'Prefers short answers.')],
        ),
        isEmpty,
      );
    });

    test(
      'profile is omitted without permission but memory still ships',
      () async {
        final block = await read(
          assistant: _assistant(useProfile: false),
          profileFields: profile,
          memories: [entry('a', 'Prefers short answers.')],
        );

        expect(block, isNot(contains('<user_profile')));
        expect(block, isNot(contains('Minh')));
        expect(block, contains('Prefers short answers.'));
        expect(block, contains('<user_memory type="identity">'));
      },
    );
  });
}

Assistant _assistant({required bool useProfile, bool memory = true}) =>
    FakeAssistant(enableMemory: memory, useUserProfile: useProfile);

class FakeAssistant extends Fake implements Assistant {
  FakeAssistant({required this.enableMemory, required this.useUserProfile});

  @override
  final bool enableMemory;
  @override
  final bool useUserProfile;
  @override
  bool get canUseUserProfile => enableMemory && useUserProfile;
  @override
  final Set<MemoryType> memoryFullInjectionTypes = const {};

  @override
  String get id => 'assistant-1';
}

class _FakeRepository extends Fake implements ChatDatabaseRepository {
  _FakeRepository(this.profile, this.memories);

  final List<UserProfileField> profile;
  final List<MemoryEntry> memories;

  @override
  Future<({List<UserProfileField> profile, List<MemoryEntry> memories})>
  readMemorySnapshotData({
    required String assistantId,
    required bool includeUserProfile,
  }) async => (
    profile: includeUserProfile ? profile : const <UserProfileField>[],
    memories: memories,
  );
}
