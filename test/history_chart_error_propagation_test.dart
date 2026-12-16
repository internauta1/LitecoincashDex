import 'package:web_dex/bloc/cex_market_data/models/graph_type.dart';
import 'dart:math';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_sdk/src/assets/asset_manager.dart';
import 'package:komodo_defi_sdk/src/transaction_history/transaction_history_manager.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:komodo_persistence_layer/komodo_persistence_layer.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/cex_market_data/models/graph_cache.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_repository.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import '../test_units/tests/utils/test_util.dart';

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Assets extends Mock implements AssetManager {}

class _Asset extends Mock implements Asset {}

class _Transactions extends Mock implements TransactionHistoryManager {}

class _Auth extends Mock implements KomodoDefiLocalAuth {}

class _Coins extends Mock implements CoinsRepo {}

class _Cache extends Mock implements PersistenceProvider<String, GraphCache> {}

class _MixedGrowth extends PortfolioGrowthRepository {
  _MixedGrowth()
    : super(
        transactionHistoryRepo: _History(),
        cacheProvider: _Cache(),
        coinsRepository: _Coins(),
        sdk: _Sdk(),
      );

  @override
  Future<List<Point<double>>> getCoinGrowthChart(
    AssetId coinId, {
    required String fiatCoinId,
    required String walletId,
    DateTime? startAt,
    DateTime? endAt,
    bool useCache = true,
    bool ignoreTransactionFetchErrors = false,
  }) async {
    if (coinId.id == 'DOGE') {
      if (useCache)
        return [const Point<double>(1, 2), const Point<double>(2, 4)];
      throw ChartIssue.noSource;
    }
    if (coinId.id == 'DASH') {
      if (useCache) return [];
      await loadChartPrices(
        () async => throw StateError(
          'No repository supports DASH/USDT for fiatPriceHistory',
        ),
      );
    }
    if (coinId.id == 'LTC') throw TransactionFetchException('offline');
    return [const Point<double>(1, 2), const Point<double>(2, 3)];
  }
}

class _History extends Mock implements TransactionHistoryRepo {}

void main() {
  test(
    'backoff keeps saved prices labelled and never appends a live total',
    () async {
      final coverage = ChartCoverage();
      final data = await _MixedGrowth().getPortfolioGrowthChart(
        [setCoin(coinAbbr: 'DOGE'), setCoin(coinAbbr: 'LTC')],
        fiatCoinId: 'USD',
        walletId: 'fixture',
        useCache: false,
        coverage: coverage,
      );
      expect(data.map((p) => p.y), [2, 4]);
      expect(coverage.saved, ['DOGE']);
      expect(coverage.missing, ['LTC']);
    },
  );
  test(
    'saved charts require the same asset, wallet, currency, derivation and freshness',
    () {
      final now = DateTime.utc(2026, 1, 1);
      final cache = GraphCache(
        coinId: 'BTC',
        fiatCoinId: 'USD',
        walletId: 'fixture',
        isHdWallet: true,
        graphType: GraphType.balanceGrowth,
        lastUpdated: now,
        graph: [const Point<double>(1, 2)],
      );
      expect(
        isUsableGrowthCache(cache, 'BTC', 'USD', 'fixture', true, now),
        isTrue,
      );
      expect(
        isUsableGrowthCache(cache, 'BTC', 'USD', 'other', true, now),
        isFalse,
      );
      expect(
        isUsableGrowthCache(cache, 'BTC', 'USD', 'fixture', false, now),
        isFalse,
      );
      expect(
        isUsableGrowthCache(cache, 'BTC', 'EUR', 'fixture', true, now),
        isFalse,
      );
      expect(
        isUsableGrowthCache(cache, 'LTC', 'USD', 'fixture', true, now),
        isFalse,
      );
      expect(
        isUsableGrowthCache(
          cache,
          'BTC',
          'USD',
          'fixture',
          true,
          now.add(const Duration(hours: 25)),
        ),
        isFalse,
      );
    },
  );

  test('only malformed data may be isolated from the remaining series', () {
    final coverage = ChartCoverage();
    expect(
      coverage.recordDataFailure('BTC', const FormatException('sensitive')),
      isTrue,
    );
    expect(coverage.recordDataFailure('LTC', RangeError('sensitive')), isTrue);
    expect(
      coverage.recordDataFailure(
        'ETH',
        const WalletChangedDisconnectException('changed'),
      ),
      isFalse,
    );
    expect(coverage.recordDataFailure('ETH', StateError('disposed')), isFalse);
    expect(coverage.missing, ['BTC', 'LTC']);
    expect(coverage.details.join(), isNot(contains('sensitive')));
  });
  test('missing price provider does not discard other assets', () async {
    final coverage = ChartCoverage();
    final points = await _MixedGrowth().getPortfolioGrowthChart(
      [
        setCoin(coinAbbr: 'BTC'),
        setCoin(coinAbbr: 'DASH'),
        setCoin(coinAbbr: 'LTC'),
      ],
      fiatCoinId: 'USD',
      walletId: 'fixture',
      useCache: false,
      coverage: coverage,
    );
    expect(points.map((p) => p.y), [2, 3]);
    expect(coverage.missing, ['DASH', 'LTC']);
    expect(coverage.details.join(' '), contains('DASH'));
  });

  test('price reads propagate a changed wallet or disposed manager', () async {
    for (final failure in <Object>[
      const WalletChangedDisconnectException('changed'),
      StateError('PriceManager has been disposed'),
    ]) {
      await expectLater(
        loadChartPrices(() async => throw failure),
        throwsA(same(failure)),
      );
    }
  });

  test(
    'partial growth excludes the missing asset and full-wallet endpoint',
    () async {
      final coverage = ChartCoverage();
      final points = await _MixedGrowth().getPortfolioGrowthChart(
        [setCoin(coinAbbr: 'BTC'), setCoin(coinAbbr: 'LTC')],
        fiatCoinId: 'USD',
        walletId: 'fixture',
        useCache: false,
        coverage: coverage,
      );
      expect(coverage.missing, ['LTC']);
      expect(points.map((p) => p.y), [2, 3]);
    },
  );
  final coin = setCoin(coinAbbr: 'KMD');
  final asset = _Asset();
  const user = KdfUser(
    walletId: WalletId(
      name: 'offline-fixture',
      authOptions: AuthOptions(derivationMethod: DerivationMethod.iguana),
    ),
    isBip39Seed: false,
  );
  late _Transactions transactions;
  late SdkTransactionHistoryRepository history;
  late PortfolioGrowthRepository chart;
  setUp(() {
    final sdk = _Sdk();
    final assets = _Assets();
    final auth = _Auth();
    final coins = _Coins();
    final cache = _Cache();
    transactions = _Transactions();
    when(() => sdk.assets).thenReturn(assets);
    when(() => assets.available).thenReturn({coin.id: asset});
    when(() => sdk.transactions).thenReturn(transactions);
    when(() => sdk.auth).thenReturn(auth);
    when(() => auth.currentUser).thenAnswer((_) async => user);
    when(() => coins.getCoinFromId(coin.id)).thenReturn(coin);
    history = SdkTransactionHistoryRepository(sdk: sdk);
    chart = PortfolioGrowthRepository(
      transactionHistoryRepo: history,
      cacheProvider: cache,
      coinsRepository: coins,
      sdk: sdk,
    );
  });
  test(
    'history provider failure reaches completed history and chart as an error',
    () async {
      when(
        () => transactions.getTransactionHistory(
          asset,
          pagination: const PagePagination(pageNumber: 1, itemsPerPage: 2000),
        ),
      ).thenThrow(
        const HistoryProviderException(
          HistoryProviderFailure.unavailable,
          statusCode: 500,
        ),
      );
      await expectLater(
        history.fetchCompletedTransactions(coin.id),
        throwsA(isA<TransactionFetchException>()),
      );
      await expectLater(
        chart.getPortfolioGrowthChart(
          [coin],
          fiatCoinId: 'USDT',
          walletId: 'offline-fixture',
          useCache: false,
        ),
        throwsA(isA<TransactionFetchException>()),
      );
    },
  );
  test(
    'valid zero-transactions response is a successful empty history',
    () async {
      when(
        () => transactions.getTransactionHistory(
          asset,
          pagination: const PagePagination(pageNumber: 1, itemsPerPage: 2000),
        ),
      ).thenAnswer(
        (_) async => const TransactionPage(
          transactions: [],
          total: 0,
          currentPage: 1,
          totalPages: 0,
        ),
      );
      expect(await history.fetchCompletedTransactions(coin.id), isEmpty);
    },
  );
}
