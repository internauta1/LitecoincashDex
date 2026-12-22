import 'package:web_dex/bloc/cex_market_data/models/graph_type.dart';
import 'dart:async';
import 'dart:math';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:komodo_defi_local_auth/src/auth/auth_session.dart';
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
      if (useCache) {
        return [const Point<double>(1, 2), const Point<double>(2, 4)];
      }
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
    if (coinId.id == 'AVAX' || coinId.id == 'BNB') {
      if (useCache) {
        return coinId.id == 'AVAX'
            ? [const Point<double>(1, 5), const Point<double>(2, 6)]
            : [];
      }
      throw TransactionFetchException(
        'provider',
        providerFailure: const HistoryProviderException(
          HistoryProviderFailure.unavailable,
          statusCode: 503,
        ),
      );
    }
    return [const Point<double>(1, 2), const Point<double>(2, 3)];
  }
}

class _History extends Mock implements TransactionHistoryRepo {}

void main() {
  test(
    'an AVAX and BNB outage preserves unrelated assets and marks saved data',
    () async {
      final coverage = ChartCoverage();
      final points = await _MixedGrowth().getPortfolioGrowthChart(
        [
          setCoin(coinAbbr: 'AVAX'),
          setCoin(coinAbbr: 'BNB'),
          setCoin(coinAbbr: 'BTC'),
        ],
        fiatCoinId: 'USD',
        walletId: 'fixture',
        useCache: false,
        coverage: coverage,
      );
      expect(points.map((p) => p.y), [7, 9]);
      expect(coverage.saved, ['AVAX']);
      expect(coverage.missing, ['BNB']);
      expect(
        coverage.details.single,
        'History service returned a server error: BNB',
      );
    },
  );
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
  late AuthSessionTracker sessions;
  late PortfolioGrowthRepository chart;
  late _Cache cache;
  setUp(() {
    final sdk = _Sdk();
    final assets = _Assets();
    final auth = _Auth();
    final coins = _Coins();
    cache = _Cache();
    transactions = _Transactions();
    sessions = AuthSessionTracker()..observe(user);
    when(
      () => auth.captureSessionContext(),
    ).thenAnswer((_) async => sessions.current!);
    registerFallbackValue(sessions.current!);
    when(() => auth.ensureSessionContextCurrent(any())).thenAnswer((
      invocation,
    ) {
      if (!sessions.isCurrent(
        invocation.positionalArguments.single as AuthSessionContext,
      )) {
        throw const AuthSessionChangedException();
      }
    });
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
    'empty refresh labels a recent graph and rejects expired or foreign history',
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
      Future<List<Point<double>>> load(
        ChartCoverage coverage,
        Duration age,
        String owner,
      ) {
        when(() => cache.get(any())).thenAnswer(
          (_) async => GraphCache(
            coinId: coin.id.id,
            fiatCoinId: 'USD',
            walletId: owner,
            isHdWallet: false,
            graphType: GraphType.balanceGrowth,
            lastUpdated: DateTime.now().subtract(age),
            graph: [const Point<double>(1, 2), const Point<double>(2, 4)],
          ),
        );
        return chart.getPortfolioGrowthChart(
          [coin],
          fiatCoinId: 'USD',
          walletId: 'offline-fixture',
          useCache: false,
          coverage: coverage,
        );
      }

      final coverage = ChartCoverage();
      final saved = await load(
        coverage,
        const Duration(minutes: 5),
        'offline-fixture',
      );
      expect(saved.map((p) => p.y), [2, 4]);
      expect(coverage.saved, [coin.abbr]);
      await expectLater(
        load(ChartCoverage(), const Duration(hours: 25), 'offline-fixture'),
        throwsA(isA<TransactionFetchException>()),
      );
      await expectLater(
        load(ChartCoverage(), Duration.zero, 'wrong-wallet'),
        throwsA(isA<TransactionFetchException>()),
      );
    },
  );
  test(
    'summary and both charts share one pending request, never a failed result',
    () async {
      final pending = Completer<TransactionPage>();
      var reads = 0;
      when(
        () => transactions.getTransactionHistory(
          asset,
          pagination: const PagePagination(pageNumber: 1, itemsPerPage: 2000),
        ),
      ).thenAnswer((_) async {
        if (++reads == 1) return pending.future;
        return const TransactionPage(
          transactions: [],
          total: 0,
          currentPage: 1,
          totalPages: 0,
        );
      });
      final checks = List.generate(
        3,
        (_) => expectLater(
          history.fetchCompletedTransactions(coin.id),
          throwsA(isA<TransactionFetchException>()),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final concurrentReads = reads;
      pending.completeError(
        const HistoryProviderException(HistoryProviderFailure.timeout),
      );
      await Future.wait(checks);
      expect(concurrentReads, 1);
      expect(await history.fetchCompletedTransactions(coin.id), isEmpty);
      expect(reads, 2);
    },
  );
  test(
    'a fresh login cannot join a pending read from the previous session',
    () async {
      final pending = Completer<TransactionPage>();
      var reads = 0;
      const empty = TransactionPage(
        transactions: [],
        total: 0,
        currentPage: 1,
        totalPages: 0,
      );
      when(
        () => transactions.getTransactionHistory(
          asset,
          pagination: const PagePagination(pageNumber: 1, itemsPerPage: 2000),
        ),
      ).thenAnswer((_) async {
        if (++reads == 1) return pending.future;
        return empty;
      });
      final previous = expectLater(
        history.fetch(coin.id),
        throwsA(isA<WalletChangedDisconnectException>()),
      );
      await Future<void>.delayed(Duration.zero);
      sessions
        ..invalidate()
        ..observe(user);
      final current = history.fetch(coin.id);
      await Future<void>.delayed(Duration.zero);
      pending.complete(empty);
      await previous;
      expect(await current, isEmpty);
      expect(reads, 2);
    },
  );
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
