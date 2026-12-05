import 'dart:async';
import 'dart:io';

import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:mocktail/mocktail.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/src/auth/storage/secure_storage.dart';
import 'package:komodo_defi_local_auth/src/auth/wallet_catalog_lock.dart';

class _Storage extends Mock implements FlutterSecureStorage {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Windows sharing violations', () {
    late _Storage backend;
    late SecureLocalStorage storage;
    const key = 'user_synthetic';
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      backend = _Storage();
      storage = SecureLocalStorage.withStorage(backend);
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('repeats a busy read and uses the fresh result', () async {
      var attempts = 0;
      when(() => backend.read(key: key)).thenAnswer((_) async {
        if (++attempts < 3) {
          throw const FileSystemException('busy', '', OSError('busy', 32));
        }
        return null;
      });
      expect(await storage.getUser('synthetic'), isNull);
      expect(attempts, 3);
    });
    for (final (code, attempts) in [(32, 4), (5, 1), (2, 1)]) {
      test('OS error $code propagates after $attempts reads', () async {
        final error = FileSystemException('failure', '', OSError('test', code));
        when(() => backend.read(key: key)).thenAnswer((_) async => throw error);
        await expectLater(
          storage.getUser('synthetic'),
          throwsA(
            code == 32
                ? isA<AuthException>().having(
                    (e) => e.type,
                    'type',
                    AuthExceptionType.apiConnectionError,
                  )
                : same(error),
          ),
        );
        verify(() => backend.read(key: key)).called(attempts);
      });
    }
  });
  test(
    'Windows active-user read waits for an in-progress record write',
    () async {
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
      final read = SecureLocalStorage.withStorage(
        const FlutterSecureStorage(),
      ).getUser('synthetic').whenComplete(() => readCompleted = true);
      try {
        await Future<void>.delayed(Duration.zero);
        expect(readCompleted, isFalse);
      } finally {
        release.complete();
        await write;
        await read;
      }
    },
  );
}
