import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:web_dex/services/gleec_market.dart';

class _LiveBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _ProbePaths extends PathProviderPlatform {
  @override
  Future<String> getApplicationCachePath() async =>
      Directory('build/preview6-probe-cache').absolute.path;
}

void main() {
  _LiveBinding();
  test(
    '6133 read-only market, peer discovery and shutdown',
    () async {
      PathProviderPlatform.instance = _ProbePaths();
      const reloaded = bool.fromEnvironment('LCC_PROBE_RELOADED');
      final market = GleecMarket(
        engine: reloaded
            ? GleecMarketEngine.reloadedPreview
            : GleecMarketEngine.gleec,
        binaryDirectory: Directory(
          reloaded
              ? 'build/preview6-provision/reloaded'
              : 'artifacts/kdf/windows',
        ).absolute.path,
        onDiagnostic: (stage) => print('6133 phase=${stage.name}'),
        onSupervisorDiagnostic: (category) =>
            print('6133 supervisor=$category'),
      );
      try {
        await market.connect();
        var peers = 0;
        for (var attempt = 0; attempt < 15 && peers == 0; attempt++) {
          peers = await market.peers();
          if (peers == 0)
            await Future<void>.delayed(const Duration(seconds: 2));
        }
        print('6133 connected peers: $peers');
        expect(peers, greaterThan(0));
        for (final coin in ['LCC', 'LCC-segwit']) {
          final book = await market.book(coin, 'LTC');
          print('$coin/LTC bids=${book.bids.length} asks=${book.asks.length}');
          for (final buy in [true, false]) {
            final best = await market.best(coin, buy: buy);
            print('$coin buy=$buy offers=${best.orders.length}');
          }
        }
      } finally {
        await market.stop();
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
