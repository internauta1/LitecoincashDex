import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:komodo_persistence_layer/komodo_persistence_layer.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/assets_overview/bloc/asset_overview_bloc.dart';
import 'package:web_dex/bloc/assets_overview/investment_repository.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/fiat_value.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss_cache.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_calculator.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import 'package:web_dex/shared/utils/balance_utils.dart';
import 'package:web_dex/views/wallet/wallet_page/wallet_main/wallet_overview.dart';

import '../test_units/tests/utils/test_util.dart';

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Active extends Mock implements ActivatedAssetsCache {}

class _Profit extends Mock implements ProfitLossRepository {}

class _Auth extends Mock implements KomodoDefiLocalAuth {}

class _Cache extends Mock
    implements PersistenceProvider<String, ProfitLossCache> {}

class _History extends Mock implements TransactionHistoryRepo {}

class _Prices extends Mock implements MarketDataManager {}

Transaction _movement(AssetId asset, int day, int units) {
  final change = Decimal.fromInt(units);
  return Transaction(
    id: 'movement-$day',
    internalId: 'movement-$day',
    assetId: asset,
    timestamp: DateTime.utc(2025, 1, day),
    confirmations: 2,
    blockHeight: day,
    from: const [],
    to: const [],
    txHash: null,
    balanceChanges: BalanceChanges(
      netChange: change,
      receivedByMe: units > 0 ? change : Decimal.zero,
      spentByMe: units < 0 ? change.abs() : Decimal.zero,
      totalAmount: change.abs(),
    ),
  );
}

ProfitLoss _row(double change, double price, double running) => ProfitLoss(
  coin: 'A0',
  profitLoss: running,
  fiatPrice: FiatValue.usd(price),
  myBalanceChange: change,
  timestamp: DateTime.utc(2025),
  internalId: 'fixture',
  receivedAmountFiatPrice: change > 0 ? change * price : 0,
  spentAmountFiatPrice: change < 0 ? -change * price : 0,
  totalAmount: change.abs(),
  txHash: 'fixture',
);

void main() {
  test(
    'wallet count, coverage, gross receipts, cumulative FIFO and spot balance are distinct',
    () async {
      final sdk = _Sdk();
      final active = _Active();
      final profit = _Profit();
      final coins = [
        for (var i = 0; i < 45; i++) setCoin(coinAbbr: 'A$i'),
        setCoin(coinAbbr: 'TEST').copyWith(isTestCoin: true),
      ];
      final supported = coins.take(45).map((coin) => coin.id).toSet();
      when(() => sdk.activatedAssetsCache).thenReturn(active);
      when(
        () => sdk.waitForEnabledAssetsToPassThreshold(
          supported,
          threshold: 0.5,
          timeout: const Duration(seconds: 30),
        ),
      ).thenAnswer((_) async => true);
      when(
        () => active.getActivatedAssetIds(),
      ).thenAnswer((_) async => supported.take(33).toSet());
      final market = _Prices();
      when(() => sdk.marketData).thenReturn(market);
      when(() => market.fiatPriceHistory(coins.first.id, any())).thenAnswer(
        (_) async => {
          DateTime.utc(2025, 1, 1): Decimal.fromInt(1000),
          DateTime.utc(2025, 1, 2): Decimal.parse('574.45'),
          DateTime.utc(2025, 1, 3): Decimal.fromInt(1100),
          DateTime.utc(2025, 1, 4): Decimal.parse('1310.43'),
        },
      );
      for (final (index, coin) in coins.take(33).indexed) {
        when(() => profit.getProfitLoss(coin.id, 'USDT', 'fixture')).thenAnswer(
          (_) async {
            if (index == 32) throw ChartIssue.prices;
            if (index != 0) return [];
            return RealisedProfitLossCalculator(sdk).getProfitFromTransactions(
              [
                _movement(coin.id, 1, 1),
                _movement(coin.id, 2, 1),
                _movement(coin.id, 3, -1),
                _movement(coin.id, 4, -1),
              ],
              coinId: coin.id,
              fiatCoinId: 'USDT',
            );
          },
        );
      }
      final bloc = AssetOverviewBloc(
        profit,
        InvestmentRepository(profitLossRepository: profit),
        sdk,
      );
      addTearDown(bloc.close);
      final loaded = bloc.stream.firstWhere(
        (s) =>
            s is PortfolioAssetsOverviewLoadSuccess ||
            s is AssetOverviewLoadFailure,
      );
      bloc.add(
        PortfolioAssetsOverviewLoadRequested(coins: coins, walletId: 'fixture'),
      );
      final data = await loaded as PortfolioAssetsOverviewLoadSuccess;
      expect(coins.length, 46);
      expect(data.testAssetIds, ['TEST']);
      expect(data.requestedAssetCount, 45);
      expect(data.inactiveAssetIds, hasLength(12));
      expect(data.unavailableAssetIds, ['A32']);
      expect(data.assetsCount, 32);
      expect(data.totalInvestment.value, closeTo(1574.45, 0.0001));
      expect(data.profitAmount.value, closeTo(835.98, 0.0001));
      expect(data.profitIncreasePercentage!.toStringAsFixed(2), '53.10');
      final balance = summarizeWalletValues([
        (balance: 2.0, price: 375.59, percent: null),
        (balance: 1.0, price: null, percent: null),
      ]);
      expect(balance.totalUsd, 751.18);
      expect(balance.change, isNull);
    },
  );

  test(
    'expired non-empty history cannot become a fresh result on an empty read',
    () async {
      final sdk = _Sdk();
      final auth = _Auth();
      final cache = _Cache();
      final history = _History();
      final coin = setCoin(coinAbbr: 'A0');
      when(() => sdk.auth).thenReturn(auth);
      when(() => auth.currentUser).thenAnswer(
        (_) async => KdfUser(
          isBip39Seed: true,
          walletId: WalletId.fromName(
            'fixture',
            const AuthOptions(derivationMethod: DerivationMethod.hdWallet),
          ),
        ),
      );
      final repo = ProfitLossRepository(
        profitLossCacheProvider: cache,
        transactionHistoryRepo: history,
        profitLossCalculator: RealisedProfitLossCalculator(sdk),
        sdk: sdk,
      );
      ProfitLossCache entry(Duration age) => ProfitLossCache(
        coinId: 'A0',
        walletId: 'fixture',
        isHdWallet: true,
        fiatCoinId: 'USDT',
        lastUpdated: DateTime.now().subtract(age),
        profitLosses: [_row(1, 10, 0)],
      );
      when(
        () => cache.get(any()),
      ).thenAnswer((_) async => entry(const Duration(hours: 25)));
      when(
        () => history.fetchCompletedTransactions(coin.id),
      ).thenAnswer((_) async => []);
      await expectLater(
        repo.getProfitLoss(coin.id, 'USDT', 'fixture'),
        throwsA(ChartIssue.history),
      );
      verify(() => history.fetchCompletedTransactions(coin.id)).called(1);
      when(
        () => cache.get(any()),
      ).thenAnswer((_) async => entry(const Duration(minutes: 2)));
      expect(
        await repo.getProfitLoss(coin.id, 'USDT', 'fixture'),
        hasLength(1),
      );
      verifyNever(() => history.fetchCompletedTransactions(coin.id));
      await expectLater(
        repo.getProfitLoss(coin.id, 'USDT', 'fixture', useCache: false),
        throwsA(ChartIssue.history),
      );
      await expectLater(
        repo.getProfitLoss(coin.id, 'USDT', 'other'),
        throwsStateError,
      );
    },
  );

  testWidgets(
    'summary explains coverage, and hides private asset lists when masked',
    (tester) async {
      final state = PortfolioAssetsOverviewLoadSuccess(
        selectedAssetIds: const ['A0'],
        requestedAssetCount: 3,
        totalInvestment: FiatValue.usd(10),
        totalValue: FiatValue.usd(1),
        profitAmount: FiatValue.usd(1),
        profitIncreasePercentage: 10,
        assetPortionPercentages: const {},
        inactiveAssetIds: const ['A1'],
        unavailableAssetIds: const ['A2'],
        testAssetIds: const ['TEST'],
      );
      for (final hidden in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 128,
                child: WalletHistoryCaption(
                  title: 'Gross inflows',
                  explanation: 'Daily prices.',
                  overview: state,
                  hideBalances: hidden,
                ),
              ),
            ),
          ),
        );
        expect(find.text('Gross inflows (1/3)'), findsOneWidget);
        final message = tester.widget<Tooltip>(find.byType(Tooltip)).message!;
        expect(message, contains('1 of 3'));
        for (final symbol in ['A1', 'A2', 'TEST']) {
          expect(message.contains(symbol), !hidden);
        }
      }
    },
  );
}
