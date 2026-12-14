import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Clears process-wide state that a test file can leave behind.
///
/// `flutter test` gives every test file its own process, so a leak between
/// files never shows up there. A warm-worker runner such as `hottest` reuses
/// one process for many files, and then anything global survives the file
/// boundary: the shared_preferences mock store, the debug platform override,
/// HTTP/IO overrides, and the image cache. A later file then fails on state
/// it never set, and passes when run alone.
///
/// `test/flutter_test_config.dart` calls this in a `tearDownAll`, so every
/// file starts from the same clean process state under either runner.
Future<void> resetProcessState() async {
  // Initialize the binding first: `imageCache` below reads
  // `PaintingBinding.instance`, which throws for a test file that never
  // created a binding (pure logic tests with no testWidgets call).
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  debugDefaultTargetPlatformOverride = null;
  HttpOverrides.global = null;
  IOOverrides.global = null;

  // shared_preferences keeps a static in-memory store for tests. Setting an
  // empty map also drops the cached SharedPreferences instance.
  SharedPreferences.setMockInitialValues(<String, Object>{});

  imageCache
    ..clear()
    ..clearLiveImages();

  binding.platformDispatcher.clearAllTestValues();
}

/// True when this process can write into a directory whose mode is 0555.
///
/// Tests that force I/O failures with `chmod` are meaningless for such a
/// process: root, and some containers, ignore permission bits, so the
/// "locked" directory stays writable and the failure path never runs. Those
/// tests must skip instead of asserting behaviour they cannot trigger.
final bool canBypassFilePermissions = _probePermissionBypass();

bool _probePermissionBypass() {
  if (Platform.isWindows) {
    return false;
  }
  final Directory probe;
  try {
    probe = Directory.systemTemp.createTempSync('kelivo-perm-probe');
  } on FileSystemException {
    return false;
  }
  try {
    final chmod = Process.runSync('chmod', <String>['0555', probe.path]);
    if (chmod.exitCode != 0) {
      return false;
    }
    try {
      File(p.join(probe.path, 'probe')).writeAsStringSync('x');
      return true;
    } on FileSystemException {
      return false;
    }
  } finally {
    Process.runSync('chmod', <String>['-R', '0700', probe.path]);
    try {
      probe.deleteSync(recursive: true);
    } on FileSystemException {
      // Best effort; the temp directory is disposable.
    }
  }
}
