import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';
import 'package:web_dex/services/dex_network/update_guard.dart';
import 'package:web_dex/services/windows_update/client.dart';
import 'package:web_dex/services/windows_update/release.dart';

class _Engine extends Mock implements IKdfOperations {}

class _Client extends Mock implements HttpClient {}

class _Request extends Mock implements HttpClientRequest {}

class _Headers extends Mock implements HttpHeaders {}

class _Response extends Mock implements HttpClientResponse {}

void main() {
  test(
    'A hidden GLEEC swap is checked on the actual secondary transport without changing networks',
    () async {
      final first = _Engine(), second = _Engine();
      final calls = <String>[];
      for (final engine in [first, second]) {
        when(() => engine.isRunning()).thenAnswer((_) async => false);
        when(
          () => engine.kdfMain(any(), logLevel: any(named: 'logLevel')),
        ).thenAnswer((_) async => KdfStartupResult.ok);
        when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
          final r = inv.positionalArguments.single as Map;
          expect(r['method'], 'active_swaps');
          expect(r['mmrpc'], '2.0');
          expect(r['params'], {'include_status': false});
          expect(
            r['userpass'],
            engine == first ? 'first-fixture' : 'second-fixture',
          );
          calls.add(engine == first ? 'primary' : 'secondary');
          return {
            'result': {
              'uuids': [if (engine == second) 'unfinished'],
            },
          };
        });
      }
      final transport = ParallelMarketOperations(
        first,
        second,
        LocalConfig(https: false, port: 17994, rpcPassword: 'second-fixture'),
        removeStartupFile: () async {},
      );
      await expectLater(
        transport.checkUpdateSafety('first-fixture'),
        throwsA(checkBlocked),
      );
      await transport.kdfMain({
        'rpc_password': 'first-fixture',
        'disable_p2p': true,
      });
      await expectLater(
        transport.checkUpdateSafety('first-fixture'),
        throwsA(busySwap),
      );
      expect(transport.market, DexNetwork.komodo);
      expect(calls, ['primary', 'secondary']);
    },
  );

  test(
    'GitHub API response, checksum, asset redirect and streamed download without network',
    () async {
      const archiveName = 'LitecoinCashDEXNext-v0.1.11-Windows-x64.zip';
      const assetUrl =
          'https://github.com/$releaseRepo/releases/download/v0.1.11';
      final zip = utf8.encode('offline portable fixture');
      final sums = utf8.encode('${sha256.convert(zip)}  $archiveName\r\n');
      final meta = utf8.encode(
        jsonEncode({
          'tag_name': 'v0.1.11',
          'draft': false,
          'prerelease': false,
          'html_url': 'https://github.com/$releaseRepo/releases/tag/v0.1.11',
          'assets': [
            for (final a in {archiveName: zip, 'SHA256SUMS': sums}.entries)
              {
                'state': 'uploaded',
                'name': a.key,
                'size': a.value.length,
                'digest': 'sha256:${sha256.convert(a.value)}',
                'browser_download_url': '$assetUrl/${a.key}',
              },
          ],
        }),
      );
      final client = _Client();
      final target = Uri.parse(
        'https://release-assets.githubusercontent.com/fixture',
      );
      void response(Uri url, List<int> bytes, {bool redirect = false}) {
        final req = _Request(), res = _Response(), headers = _Headers();
        when(() => client.getUrl(url)).thenAnswer((_) async => req);
        when(() => req.headers).thenReturn(headers);
        when(() => req.close()).thenAnswer((_) async => res);
        when(() => res.statusCode).thenReturn(redirect ? 302 : 200);
        when(() => res.isRedirect).thenReturn(redirect);
        when(() => res.headers).thenReturn(headers);
        when(() => headers.value('location')).thenReturn(target.toString());
        when(() => res.contentLength).thenReturn(bytes.length);
        when(() => res.drain<void>()).thenAnswer((_) async {});
        when(
          () => res.timeout(const Duration(seconds: 20)),
        ).thenAnswer((_) => Stream.value(bytes));
        when(
          () => res.timeout(const Duration(seconds: 45)),
        ).thenAnswer((_) => Stream.value(bytes));
      }

      response(latestRelease, meta);
      response(Uri.parse('$assetUrl/SHA256SUMS'), sums);
      response(Uri.parse('$assetUrl/$archiveName'), [], redirect: true);
      response(target, zip);
      final temp = await Directory.systemTemp.createTemp('lcc-feed-fixture');
      addTearDown(() => temp.delete(recursive: true));
      await HttpOverrides.runZoned(() async {
        final releaseClient = ReleaseClient();
        final remote = await releaseClient.check('0.1.10');
        final file = File('${temp.path}/download.zip');
        await releaseClient.download(remote!, file, (_) {});
        expect(file.readAsBytesSync(), zip);
        releaseClient.close();
      }, createHttpClient: (_) => client);
    },
  );
}
