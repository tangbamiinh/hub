import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'support/process_state.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Reset process-wide state after every test file. Warm-worker runners
  // (hottest) reuse one process for many files, so any global a file leaves
  // dirty makes a later file fail while it passes on its own.
  tearDownAll(resetProcessState);
  await testMain();
}
