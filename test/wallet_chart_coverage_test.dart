import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart'
    show ProfitLossExtension;
import 'dart:math';
import 'package:web_dex/bloc/cex_market_data/charts.dart' show Charts;
import 'package:flutter/material.dart';
import 'package:decimal/decimal.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_sdk/src/market_data/market_data_manager.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_calculator.dart';
import 'package:web_dex/views/wallet/coin_details/coin_details_info/charts/history_notice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import 'package:web_dex/views/wallet/wallet_page/common/expandable_coin_list_item.dart';
import '../test_units/tests/utils/test_util.dart';

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Prices extends Mock implements MarketDataManager {}

void main() {
  test(
    'historical requests do not overlap and one failed request does not stall the queue',
    () async {
      final sdk = Object();
      var running = 0;
      var peak = 0;
      final results = await Future.wait([
        for (var i = 0; i < 6; i++)
          ChartPriceQueue.forSdk(sdk)
              .read(() async {
                running++;
                if (running > peak) peak = running;
                await Future<void>.delayed(Duration.zero);
                running--;
                if (i == 1) throw Exception('offline');
                return {DateTime.utc(2025): Decimal.one};
              })
              .then((_) => true, onError: (Object err) => false),
      ]);
      expect(peak, 1);
      expect(results, [true, false, true, true, true, true]);
    },
  );

  testWidgets('empty valid series and failed assets are distinguished', (
    tester,
  ) async {
    final coverage = ChartCoverage()
      ..complete()
      ..mark('LTC', ChartIssue.prices)
      ..miss(
        'BTC',
        TransactionFetchException(
          'private',
          providerFailure: const HistoryProviderException(
            HistoryProviderFailure.timeout,
          ),
        ),
      );
    var retried = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryNotice(
            issues: coverage.details,
            profit: true,
            hasResponses: coverage.hasResponses,
            retry: () {
              retried = true;
            },
          ),
        ),
      ),
    );
    expect(find.textContaining('No realized'), findsOneWidget);
    expect(find.text('Historical prices unavailable: LTC'), findsOneWidget);
    expect(find.text('History request timed out: BTC'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    await tester.tap(find.text('Retry'));
    expect(retried, isTrue);
  });

  testWidgets('partial chart details expose exclusions and allow retry', (
    tester,
  ) async {
    var retried = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryNotice(
            issues: const ['Incomplete acquisition history: BTC'],
            profit: false,
            hasChart: true,
            hasResponses: true,
            retry: () {
              retried = true;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('Partial history'));
    await tester.pumpAndSettle();
    expect(find.text('Incomplete acquisition history: BTC'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(retried, isTrue);
  });

  final asset = setCoin(coinAbbr: 'BTC').id;
  Transaction tx(int day, int value) {
    final amount = Decimal.fromInt(value);
    return Transaction(
      id: 'fixture',
      internalId: 'fixture',
      assetId: asset,
      timestamp: DateTime.utc(2025, 1, day),
      confirmations: 2,
      blockHeight: 1,
      from: const [],
      to: const [],
      txHash: null,
      balanceChanges: BalanceChanges(
        netChange: amount,
        receivedByMe: value > 0 ? amount : Decimal.zero,
        spentByMe: value < 0 ? amount.abs() : Decimal.zero,
        totalAmount: amount.abs(),
      ),
    );
  }

  Point<double> quote(int day) =>
      Point(DateTime.utc(2025, 1, day).millisecondsSinceEpoch.toDouble(), 3.0);
  test('withdrawal with missing funds cannot rewrite earlier dollars', () {
    expect(
      () => Charts.mergeTransactionsWithPortfolioOHLC(
        [tx(1, 2), tx(2, -10)],
        [quote(1), quote(2)],
      ),
      throwsA(ChartIssue.lots),
    );
  });
  test('unsorted prices and simultaneous movements share one cutoff', () {
    final prices = [quote(2), quote(1)];
    final values = Charts.mergeTransactionsWithPortfolioOHLC([
      tx(2, -1),
      tx(1, 4),
      tx(2, 2),
    ], prices);
    expect(values.map((p) => p.y), [12, 15]);
  });

  Future<List<double>> calculate(
    List<Transaction> transactions,
    List<int> prices,
  ) async {
    final sdk = _Sdk();
    final market = _Prices();
    when(() => sdk.marketData).thenReturn(market);
    when(() => market.fiatPriceHistory(asset, any())).thenAnswer(
      (_) async => {
        for (var i = 0; i < prices.length; i++)
          DateTime.utc(2025, 1, i + 1): Decimal.fromInt(prices[i]),
      },
    );
    final result = await RealisedProfitLossCalculator(sdk)
        .getProfitFromTransactions(
          transactions,
          coinId: asset,
          fiatCoinId: 'USDT',
        );
    expect(result.disposalCosts().map((p) => p.y), [30, 20]);
    return result.map((r) => r.profitLoss).toList();
  }

  test('FIFO consumes multiple lots at their own prices', () async {
    expect(
      await calculate(
        [tx(1, 1), tx(2, 2), tx(3, -2), tx(4, -1)],
        [10, 20, 30, 25],
      ),
      [0, 0, 30, 35],
    );
  });
  test('missing prices and missing cost basis stay separate', () async {
    await expectLater(calculate([tx(1, 1)], []), throwsA(ChartIssue.prices));
    await expectLater(calculate([tx(2, 1)], [20]), throwsA(ChartIssue.prices));
    await expectLater(calculate([tx(1, -1)], [20]), throwsA(ChartIssue.lots));
  });

  test('incomplete history needs real points and is scoped to the request', () {
    final coverage = ChartCoverage();
    final error = TransactionFetchException('offline');
    coverage.miss('LTC', error);
    coverage.miss('BTC');
    coverage.check(true);
    expect(coverage.missing, ['BTC', 'LTC']);
    expect(() => coverage.check(false), throwsA(same(error)));
    ChartCoverage().check(false);
  });
  test('stale zero rows cannot represent a positive SegWit balance', () {
    BalanceInfo amount(String n) =>
        BalanceInfo.fromJson({'spendable': n, 'unspendable': '0'});
    final total = amount('0.00313853');
    AssetPubkeys rows(List<String> values) => AssetPubkeys(
      assetId: setCoin(coinAbbr: 'BTC-segwit').id,
      availableAddressesCount: values.length,
      syncStatus: SyncStatusEnum.values.first,
      keys: [
        for (final value in values)
          PubkeyInfo(
            address: 'fixture',
            derivationPath: null,
            chain: null,
            balance: amount(value),
            coinTicker: 'BTC-segwit',
          ),
      ],
    );
    expect(addressBalancesMatch(rows(['0', '0', '0', '0']), total), isFalse);
    expect(
      addressBalancesMatch(rows(['0', '0.003', '0', '0.00013853']), total),
      isTrue,
    );
    expect(addressBalancesMatch(rows(['0']), null), isFalse);
    expect(addressBalancesMatch(rows(['0']), amount('0')), isTrue);
  });
}
