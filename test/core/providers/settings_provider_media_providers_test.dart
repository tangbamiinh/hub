import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:Kelivo/core/database/app_database.dart';
import 'package:Kelivo/core/database/business_preferences.dart';
import 'package:Kelivo/core/database/business_repository.dart';
import 'package:Kelivo/core/database/business_settings_router.dart';
import 'package:Kelivo/core/models/media_provider.dart';
import 'package:Kelivo/core/providers/settings_provider.dart';

Map<String, dynamic> _row({
  String id = 'img1',
  MediaKind kind = MediaKind.image,
  String type = 'openai',
  bool enabled = true,
}) => {
  'id': id,
  'name': 'Images',
  'kind': kind.wireName,
  'type': type,
  'baseUrl': 'https://images.example.com/v1',
  'apiKey': 'sk-stored',
  'model': 'sdxl',
  'enabled': enabled,
  'aspectRatio': '1:1',
  'resolution': '1024x1024',
  'durationSeconds': 0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late BusinessRepository repository;

  Future<void> seed(Map<String, Object?> values) async {
    await repository.replaceSnapshot(
      BusinessSettingsRouter.normalizeAndRoute(values),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    database = AppDatabase(NativeDatabase.memory());
    repository = BusinessRepository(database);
    await seed({
      'media_providers_v1': jsonEncode([
        _row(),
        // Malformed row: ignored instead of wiping the valid one.
        {'kind': 'image'},
      ]),
    });
  });

  tearDown(() async {
    await database.close();
  });

  test('loads valid rows and survives a malformed one', () async {
    final settings = SettingsProvider(BusinessPreferences(repository));
    await settings.loaded;

    // The malformed row has no id, so it is dropped; the valid row survives.
    expect(settings.mediaProviders, hasLength(1));
    expect(settings.mediaProviders.single.id, 'img1');
    final provider = settings.mediaProviderFor(MediaKind.image);
    expect(provider, isNotNull);
    expect(provider!.name, 'Images');
    expect(provider.isConfigured, isTrue);
  });

  test('per-kind lookup ignores disabled and unconfigured providers', () async {
    await seed({
      'media_providers_v1': jsonEncode([
        _row(enabled: false),
        _row(id: 'vid', kind: MediaKind.video, type: 'vllmomni'),
      ]),
    });
    final settings = SettingsProvider(BusinessPreferences(repository));
    await settings.loaded;

    expect(settings.mediaProviderFor(MediaKind.image), isNull);
    expect(settings.mediaProviderFor(MediaKind.video)?.id, 'vid');
  });

  test('setMediaProviders persists JSON that reloads identically', () async {
    final settings = SettingsProvider(BusinessPreferences(repository));
    await settings.loaded;

    const saved = MediaProviderOptions(
      id: 'music',
      name: 'Music',
      kind: MediaKind.music,
      type: 'yue2',
      baseUrl: 'https://music.example.com/v1',
      apiKey: 'music-key',
      model: 'yue2',
      durationSeconds: 90,
    );
    await settings.setMediaProviders(const [saved]);

    final reloaded = SettingsProvider(BusinessPreferences(repository));
    await reloaded.loaded;
    expect(reloaded.mediaProviders.single.id, 'music');
    expect(reloaded.mediaProviders.single.durationSeconds, 90);
    expect(reloaded.mediaProviderFor(MediaKind.music)?.apiKey, 'music-key');
  });

  test('media_providers_v1 is a preference key, not a business value', () {
    final routed = BusinessSettingsRouter.normalizeAndRoute({
      'media_providers_v1': jsonEncode([_row()]),
    });
    expect(routed.preferences.keys, contains('media_providers_v1'));
  });
}
