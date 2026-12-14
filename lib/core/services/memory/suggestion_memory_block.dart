import '../../database/chat_database_repository.dart';
import '../../models/assistant.dart';
import '../../models/memory_entry.dart';
import '../../utils/token_estimator.dart';
import 'memory_block_builder.dart';
import 'memory_prompts.dart';

/// Entries of one type a suggestion prompt may carry before summarising.
const int suggestionMemoryMaxItems = 200;

/// Token ceiling for the whole block, user profile included.
const int suggestionMemoryMaxTokens = 24000;

/// Memory context for chat-suggestion generation.
///
/// Chat injection is deliberately narrow — the newest [fallbackMaxItems] per
/// type with the rest summarised — because it rides on every turn of every
/// conversation. Suggestions run once per reply, try to name the *next* thing
/// the user wants, and are much better when they can see the whole store: the
/// tools the user actually runs, the project they are on, the preferences they
/// wrote down. So this reads everything up to [maxItems] per type, and falls
/// back to the chat caps when the store is heavy enough to pass [maxTokens].
///
/// Returns '' when the store holds nothing worth sending, so callers can keep
/// the memory-free prompt instead of an empty block. Memory switched off on the
/// assistant means no block at all, same as chat injection.
Future<String> readSuggestionMemoryBlock({
  required ChatDatabaseRepository repository,
  required Assistant assistant,
  required MemoryPromptLang lang,
  required int fallbackMaxItems,
  int maxItems = suggestionMemoryMaxItems,
  int maxTokens = suggestionMemoryMaxTokens,
}) async {
  if (!assistant.enableMemory) return '';
  final data = await repository.readMemorySnapshotData(
    assistantId: assistant.id,
    includeUserProfile: assistant.canUseUserProfile,
  );
  final memories = data.memories;
  final profile = data.profile;
  final profileEmpty = profile.every((field) => field.value.trim().isEmpty);
  if (memories.isEmpty && profileEmpty) return '';

  final totals = <MemoryType, int>{};
  for (final entry in memories) {
    totals.update(entry.type, (count) => count + 1, ifAbsent: () => 1);
  }

  String render({required int perType, required Set<MemoryType> fullTypes}) {
    final profileBlock = assistant.canUseUserProfile
        ? MemoryBlockBuilder.buildProfileBlock(fields: profile, lang: lang)
        : '';
    final block = MemoryBlockBuilder.buildMemoryBlock(
      visible: memories,
      totalByType: totals,
      lang: lang,
      maxItems: perType,
      fullInjectionTypes: fullTypes,
    );
    return MemoryBlockBuilder.buildFullSnapshotPrefix(
      profileBlock,
      block,
      lang,
    );
  }

  final full = render(perType: maxItems, fullTypes: MemoryType.values.toSet());
  if (estimateTokensFromBytes(utf8ByteLength(full)) <= maxTokens) return full;
  // Same ceiling the conversation itself pays, so a pathological store cannot
  // make one suggestion call cost more than a chat turn.
  return render(
    perType: fallbackMaxItems,
    fullTypes: assistant.memoryFullInjectionTypes,
  );
}
