import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:web_dex/services/dex_network/encrypted_wallet_copy.dart';

// Synthetic encrypted envelope only: not a mnemonic, usable wallet or password.
String envelope([int value = 0]) => jsonEncode({
  'version': 1,
  'encryption_algorithm': 'AES256CBC',
  'key_derivation_details': {
    'Argon2': {
      'params': {
        'algorithm': 'argon2id',
        'version': 19,
        'm_cost': 65536,
        't_cost': 2,
        'p_cost': 1,
        'output_len': 32,
      },
      'salt_aes': base64Encode(List.filled(16, 0)),
      'salt_hmac': base64Encode(List.filled(16, 1)),
    },
  },
  'iv': base64Encode(List.filled(16, 0)),
  'ciphertext': base64Encode(List.filled(32, value)),
  'tag': base64Encode(List.filled(32, 0)),
});

void main() {
  late Directory fixture;
  late File original, copy;
  setUp(() async {
    fixture = await Directory.systemTemp.createTemp('lcc-synthetic-copy-');
    original = File(p.join(fixture.path, 'Synthetic.json'));
    copy = File(p.join(fixture.path, 'network-6133', 'Synthetic.json'));
    await original.writeAsString(envelope());
  });
  tearDown(() async {
    await fixture.delete(recursive: true);
  });
  test(
    'copy is byte-identical, original unchanged, repeated start idempotent',
    () async {
      final before = await original.readAsBytes();
      await prepare6133WalletCopies(fixture);
      expect(await copy.readAsBytes(), before);
      await prepare6133WalletCopies(fixture);
      expect(await original.readAsBytes(), before);
      expect(await copy.readAsBytes(), before);
    },
    skip: !Platform.isWindows,
  );
  test(
    'operational records and unrelated files never copied',
    () async {
      await File(p.join(fixture.path, 'orders.db')).writeAsString('synthetic');
      final nested = await Directory(
        p.join(fixture.path, 'wallet-hash'),
      ).create();
      await File(p.join(nested.path, 'swaps.json')).writeAsString('{}');
      await prepare6133WalletCopies(fixture);
      expect(
        Directory(copy.parent.path).listSync().map((e) => p.basename(e.path)),
        ['Synthetic.json'],
      );
    },
    skip: !Platform.isWindows,
  );
  test(
    'different copy is refused without replacing either file',
    () async {
      await prepare6133WalletCopies(fixture);
      await copy.writeAsString(envelope(1));
      await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
      expect(await copy.readAsString(), envelope(1));
      expect(await original.readAsString(), envelope());
    },
    skip: !Platform.isWindows,
  );
  test('changed original refuses stale password envelope', () async {
    await prepare6133WalletCopies(fixture);
    await original.writeAsString(envelope(2));
    await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
    expect(await copy.readAsString(), envelope());
  }, skip: !Platform.isWindows);
  test(
    'plaintext or unknown envelope refused before any wallet copy',
    () async {
      await File(
        p.join(fixture.path, 'Other.json'),
      ).writeAsString('{"plaintext":"synthetic"}');
      await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
      expect(await copy.exists(), isFalse);
    },
    skip: !Platform.isWindows,
  );
  test(
    'existing unprotected directory refused, not silently repaired',
    () async {
      await copy.parent.create();
      await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
      expect(await copy.exists(), isFalse);
    },
    skip: !Platform.isWindows,
  );
  test('target file instead of directory is refused', () async {
    await File(copy.parent.path).writeAsString('synthetic');
    await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
    expect(await original.readAsString(), envelope());
  }, skip: !Platform.isWindows);
  test(
    'junction destination refused without touching its target',
    () async {
      final elsewhere = await Directory(
        p.join(fixture.path, 'elsewhere'),
      ).create();
      final result = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-Command',
          r"New-Item -ItemType Junction -Path $env:LCC_LINK -Target $env:LCC_DEST | Out-Null",
        ],
        environment: {'LCC_LINK': copy.parent.path, 'LCC_DEST': elsewhere.path},
      );
      expect(result.exitCode, 0);
      try {
        await expectLater(prepare6133WalletCopies(fixture), throwsStateError);
        expect(elsewhere.listSync(), isEmpty);
      } finally {
        await Link(copy.parent.path).delete();
      }
    },
    skip: !Platform.isWindows,
  );
}
