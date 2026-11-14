import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:komodo_cex_market_data/komodo_cex_market_data.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_sdk/src/assets/asset_manager.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/price_chart_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/price_chart_event.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/price_chart_state.dart';
import '../test_units/tests/utils/test_util.dart';

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Assets extends Mock implements AssetManager {}

class _Asset extends Mock implements Asset {}

class _Repo extends Mock implements CexRepository {}

class _History extends SparklineRepository {
  _History(this.provider) : super([]);
  final CexRepository provider;
  @override
  Future<T> tryRepositoriesInOrder<T>(
    AssetId id,
    QuoteCurrency currency,
    PriceRequestType type,
    Future<T> Function(CexRepository) operation,
    String name, {
    int maxTotalAttempts = 3,
  }) => operation(provider);
}

void main() {
  test(
    'failed history retains BTC and a period change requests intraday candles for BTC',
    () async {
      final sdk = _Sdk(),
          assets = _Assets(),
          asset = _Asset(),
          provider = _Repo();
      final id = setCoin(coinAbbr: 'BTC').id;
      when(() => sdk.assets).thenReturn(assets);
      when(() => assets.available).thenReturn({});
      when(() => assets.findAssetsByConfigId('BTC')).thenReturn({asset});
      when(() => asset.id).thenReturn(id);
      when(
        () => provider.getCoinOhlc(
          id,
          Stablecoin.usdt,
          GraphInterval.oneDay,
          startAt: any(named: 'startAt'),
          endAt: any(named: 'endAt'),
        ),
      ).thenThrow(StateError('offline failure'));
      final now = DateTime.now().toUtc();
      when(
        () => provider.getCoinOhlc(
          id,
          Stablecoin.usdt,
          GraphInterval.oneMinute,
          startAt: any(named: 'startAt'),
          endAt: any(named: 'endAt'),
        ),
      ).thenAnswer(
        (_) async => CoinOhlc.fromConstantPrice(
          startAt: now.subtract(const Duration(minutes: 5)),
          endAt: now,
          intervalSeconds: 60,
        ),
      );
      final bloc = PriceChartBloc(sdk, _History(provider));
      addTearDown(bloc.close);
      final failed = bloc.stream.firstWhere(
        (s) => s.status == PriceChartStatus.failure,
      );
      bloc.add(
        const PriceChartStarted(symbols: ['BTC'], period: Duration(days: 30)),
      );
      expect((await failed).symbols, ['BTC']);
      final loaded = bloc.stream.firstWhere(
        (s) => s.status == PriceChartStatus.success,
      );
      bloc.add(const PriceChartPeriodChanged(Duration(hours: 1)));
      final state = await loaded;
      expect(state.symbols, ['BTC']);
      expect(state.data.single.data.length, greaterThan(1));
      expect(
        state.data.single.data.last.unixTimestamp -
            state.data.single.data.first.unixTimestamp,
        lessThan(3600000),
      );
    },
  );
}
