import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/src/auth/storage/secure_storage.dart';
import 'package:komodo_defi_local_auth/src/auth/wallet_catalog_lock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows active-user read waits for an in-progress record write', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    FlutterSecureStorage.setMockInitialValues({});
    final release = Completer<void>();
    final entered = Completer<void>();
    final write = withWalletRecordLock(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    var readCompleted = false;
    final read = SecureLocalStorage.withStorage(const FlutterSecureStorage())
        .getUser('synthetic').whenComplete(() => readCompleted = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(readCompleted, isFalse);
    } finally {
      release.complete();
      await write;
      await read;
    }
  });
}
