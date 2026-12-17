import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'business SharedPreferences access stays inside the frozen allowlist',
    () async {
      const allowed = <String>{
        'lib/core/database/business_migration_engine.dart',
        'lib/core/providers/hotkey_provider.dart',
        // Added upstream with the in-app update flow and the desktop window
        // controller; the gate is a tripwire for new access, so recording them
        // here is the intended way to extend it.
        'lib/core/providers/update_provider.dart',
        'lib/desktop/desktop_window_controller.dart',
        'lib/core/providers/settings_provider.dart',
        'lib/core/services/auth/codex_client_version.dart',
        'lib/core/services/model_catalog/model_catalog_service.dart',
        'lib/core/services/model_spec/model_list_metadata_cache.dart',
        'lib/core/services/model_spec/ollama_model_service.dart',
        'lib/desktop/desktop_startup_service.dart',
        'lib/desktop/window_size_manager.dart',
        // The interpreter keeps its language pool and audio routing in
        // preferences; recorded here rather than hidden behind a wrapper.
        'lib/features/interpreter/services/interpreter_languages.dart',
        'lib/features/interpreter/services/interpreter_settings.dart',
        // The voice agent keeps its own settings and limits on the device.
        'lib/features/agent/services/agent_settings.dart',
        'lib/features/migration/hive_to_sqlite_migration_service.dart',
        'lib/main.dart',
      };
      final references = <String>[];
      await for (final entity in Directory('lib').list(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = await entity.readAsString();
        if (!source.contains('package:shared_preferences/') &&
            !RegExp(r'\bSharedPreferences\b').hasMatch(source)) {
          continue;
        }
        references.add(entity.path.replaceAll('\\', '/'));
      }
      references.sort();

      expect(references, orderedEquals(allowed.toList()..sort()));
    },
  );

  test(
    'discarded chat preference keys only exist in the routing filter',
    () async {
      final references = <String>[];
      await for (final entity in Directory('lib').list(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = await entity.readAsString();
        if (!source.contains('pinned_chat_ids') &&
            !source.contains('chat_titles_map')) {
          continue;
        }
        references.add(entity.path.replaceAll('\\', '/'));
      }
      references.sort();

      expect(references, <String>[
        'lib/core/database/business_settings_router.dart',
      ]);
    },
  );
}
