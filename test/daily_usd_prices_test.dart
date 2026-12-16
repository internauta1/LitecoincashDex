import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:web_dex/bloc/cex_market_data/common/daily_usd_prices.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss_cache.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/fiat_value.dart';

void main() {
  final date = DateTime.utc(2025, 1, 1);
  Future<Map<DateTime, Decimal>> fallback(
    DailyUsdPrices prices, {
    String ticker = 'AVN',
  }) => prices.read(
    ticker: ticker,
    paprikaId: 'avn-avian',
    currency: 'USDT',
    dates: [date, date.add(const Duration(days: 1))],
    primary: () async => throw ChartIssue.noSource,
  );
  test(
    'daily history uses no wallet fields, coalesces reads and never fills gaps',
    () async {
      var calls = 0;
      final prices = DailyUsdPrices(
        client: () => MockClient((request) async {
          calls++;
          expect(request.url.host, 'api.coinpaprika.com');
          expect(request.url.path, '/v1/tickers/avn-avian/historical');
          expect(
            request.url.queryParameters.keys,
            unorderedEquals(['interval', 'start', 'quote']),
          );
          expect(request.followRedirects, isFalse);
          return http.Response(
            '[{"timestamp":"2025-01-01T00:00:00Z","price":0.00000226}]',
            200,
          );
        }),
      );
      final result = await Future.wait([fallback(prices), fallback(prices)]);
      expect(result.first, {date: Decimal.parse('0.00000226')});
      await expectLater(
        fallback(prices, ticker: 'AVAX'),
        throwsA(ChartIssue.noSource),
      );
      expect(calls, 1);
    },
  );
  test(
    'BTC, DOGE and LTC use verified daily quotes across address formats',
    () async {
      const ids = {
        'BTC': 'btc-bitcoin',
        'BTC-segwit': 'btc-bitcoin',
        'DOGE': 'doge-dogecoin',
        'LTC': 'ltc-litecoin',
        'LTC-segwit': 'ltc-litecoin',
      };
      final calls = <String>[];
      final prices = DailyUsdPrices(
        client: () => MockClient((request) async {
          calls.add(request.url.path);
          return http.Response(
            '[{"timestamp":"2025-01-01T00:00:00Z","price":3}]',
            200,
          );
        }),
      );
      for (final entry in ids.entries) {
        final result = await prices.read(
          ticker: entry.key,
          paprikaId: entry.value,
          currency: 'USDT',
          dates: [date],
          primary: () async => throw ChartIssue.noSource,
        );
        expect(result[date], Decimal.fromInt(3));
        await expectLater(
          fallback(prices, ticker: entry.key),
          throwsA(ChartIssue.noSource),
        );
      }
      expect(calls, [
        '/v1/tickers/btc-bitcoin/historical',
        '/v1/tickers/doge-dogecoin/historical',
        '/v1/tickers/ltc-litecoin/historical',
      ]);
    },
  );
  test('a valid primary price is retained when the fallback fails', () async {
    final prices = DailyUsdPrices(
      client: () => MockClient((_) async => http.Response('', 500)),
    );
    final result = await prices.read(
      ticker: 'DOGE',
      paprikaId: 'doge-dogecoin',
      currency: 'USD',
      dates: [date, date.add(const Duration(days: 1))],
      primary: () async => {date: Decimal.one},
    );
    expect(result, {date: Decimal.one});
  });
  test('no fallback for stale sessions', () async {
    await expectLater(
      DailyUsdPrices().read(
        ticker: 'AVN',
        paprikaId: 'avn-avian',
        currency: 'USD',
        dates: [date],
        primary: () async => throw StateError('disposed'),
      ),
      throwsStateError,
    );
  });
  test('server errors and malformed data never become zero', () async {
    for (final code in [500, 302, 200]) {
      final prices = DailyUsdPrices(
        client: () => MockClient((_) async => http.Response('[]', code)),
      );
      await expectLater(fallback(prices), throwsA(isA<ChartIssue>()));
    }
    final error = TransactionFetchException(
      'private',
      providerFailure: const HistoryProviderException(
        HistoryProviderFailure.unavailable,
        statusCode: 500,
      ),
    );
    final coverage = ChartCoverage()..miss('BNB', error);
    expect(
      coverage.details.single,
      'History service returned a server error: BNB',
    );
    expect(allowSavedHistory(error), isTrue);
    expect(allowSavedHistory(TransactionFetchException('unknown')), isFalse);
  });
  test('saved profit requires correct owner, asset, date and account type', () {
    final entry = ProfitLossCache(
      coinId: 'AVAX',
      fiatCoinId: 'USDT',
      walletId: 'a',
      isHdWallet: true,
      lastUpdated: date,
      profitLosses: [
        ProfitLoss(
          profitLoss: 5,
          coin: 'AVAX',
          fiatPrice: FiatValue.usd(1),
          internalId: 'fixture',
          myBalanceChange: 1,
          receivedAmountFiatPrice: 1,
          spentAmountFiatPrice: 0,
          timestamp: date,
          totalAmount: 1,
          txHash: 'fixture',
        ),
      ],
    );
    expect(entry.matchesRecentChart('AVAX', 'USDT', 'a', true, date), isTrue);
    expect(entry.matchesRecentChart('AVAX', 'USDT', 'b', true, date), isFalse);
    expect(entry.matchesRecentChart('BNB', 'USDT', 'a', true, date), isFalse);
    expect(entry.matchesRecentChart('AVAX', 'USDT', 'a', false, date), isFalse);
    expect(
      entry.matchesRecentChart(
        'AVAX',
        'USDT',
        'a',
        true,
        date.add(const Duration(hours: 25)),
      ),
      isFalse,
    );
    expect(
      entry.matchesRecentChart(
        'AVAX',
        'USDT',
        'a',
        true,
        date.subtract(const Duration(seconds: 1)),
      ),
      isFalse,
    );
  });
}
