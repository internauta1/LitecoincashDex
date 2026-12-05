import 'dart:io';

import 'package:flutter_secure_storage_windows/src/flutter_secure_storage_windows_ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TempSupport extends PathProviderPlatform {
  _TempSupport(this.directory);
  final Directory directory;
  @override
  Future<String?> getApplicationSupportPath() async => directory.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Windows encrypted wallet metadata', () {
    late Directory directory;
    late File record;
    late PathProviderPlatform previous;
    const options = {'useBackwardCompatibility': 'false'};
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('lcc-store-test-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TempSupport(directory);
      record = File('${directory.path}/$encryptedJsonFileName');
    });
    tearDown(() async {
      PathProviderPlatform.instance = previous;
      await directory.delete(recursive: true);
    });
    test('concurrent plugin instances preserve every saved entry', () async {
      final keys = List.generate(12, (i) => 'synthetic-$i');
      await Future.wait(
        keys.map(
          (key) => FlutterSecureStorageWindows().write(
            key: key,
            value: key,
            options: options,
          ),
        ),
      );
      expect(await DpapiJsonFileMapStorage().load(options), {
        for (final key in keys) key: key,
      });
    });
    test(
      'an unreadable encrypted record survives both read and write',
      () async {
        final original = List<int>.generate(40, (i) => i);
        await record.writeAsBytes(original);
        final backend = FlutterSecureStorageWindows();
        await expectLater(
          backend.read(key: 'example', options: options),
          throwsA(anything),
        );
        await expectLater(
          backend.write(key: 'example', value: 'sample', options: options),
          throwsA(anything),
        );
        expect(await record.readAsBytes(), original);
      },
    );
    test(
      'a completed replacement can be reopened and leaves no staging files',
      () async {
        final backend = DpapiJsonFileMapStorage();
        await backend.save({'assets': 'LCC,LTC'}, options);
        final before = await record.readAsBytes();
        await backend.save({'assets': 'LCC,LTC,BTC'}, options);
        expect(await DpapiJsonFileMapStorage().load(options), {
          'assets': 'LCC,LTC,BTC',
        });
        expect(await record.readAsBytes(), isNot(before));
        expect(await directory.list().length, 1);
      },
    );
  }, skip: !Platform.isWindows);
}
