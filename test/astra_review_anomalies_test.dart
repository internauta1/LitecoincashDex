// Regression tests for the defects reproduced in Preview 4.
// No wallet, KDF, network, or real transaction data is used.
import 'dart:async';

import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/assets_overview/bloc/asset_overview_bloc.dart';
import 'package:web_dex/bloc/assets_overview/investment_repository.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/fiat_value.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_repository.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/common/read_request_scope.dart';
import '../test_units/tests/utils/test_util.dart';

class _Auth extends Mock implements KomodoDefiLocalAuth {}

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Profit extends Mock implements ProfitLossRepository {}

class _Investment extends Mock implements InvestmentRepository {}

class _Growth extends Mock implements PortfolioGrowthRepository {}

class _Balances extends Mock implements BalanceManager {}

class _Active extends Mock implements ActivatedAssetsCache {}

class _Row extends Mock implements ProfitLoss {}

void main() {
  final coin = setCoin(coinAbbr: 'KMD');
  const wallet = 'synthetic-review-wallet';

  for (final investmentAmount in [0.0, 100.0]) {
    test(
      'profit 10 with investment $investmentAmount has a defined percentage policy',
      () async {
        final profit = _Profit();
        final investment = _Investment();
        final row = _Row();
        when(() => row.profitLoss).thenReturn(10);
        when(
          () => profit.getProfitLoss(coin.id, 'USDT', wallet),
        ).thenAnswer((_) async => [row]);
        when(
          () => investment.calculateTotalInvestment(wallet, [coin]),
        ).thenAnswer((_) async => FiatValue.usd(investmentAmount));
        final bloc = AssetOverviewBloc(profit, investment, _Sdk());
        addTearDown(bloc.close);
        final loaded = bloc.stream.firstWhere(
          (s) => s is AssetOverviewLoadSuccess,
        );
        bloc.add(AssetOverviewLoadRequested(coin: coin, walletId: wallet));
        final state = await loaded as AssetOverviewLoadSuccess;
        expect(
          state.investmentReturnPercentage,
          investmentAmount == 0 ? null : 10,
        );
      },
    );
  }

  test(
    'portfolio refresh reports partial coverage and recovers on retry',
    () async {
      final sdk = _Sdk();
      final active = _Active();
      final profit = _Profit();
      final second = setCoin(coinAbbr: 'LTC');
      when(() => sdk.activatedAssetsCache).thenReturn(active);
      when(
        () => active.getActivatedAssetIds(),
      ).thenAnswer((_) async => {coin.id, second.id});
      when(
        () => sdk.waitForEnabledAssetsToPassThreshold(
          {coin.id, second.id},
          threshold: 0.5,
          timeout: const Duration(seconds: 30),
        ),
      ).thenAnswer((_) async => true);
      var unavailable = false;
      when(
        () => profit.getProfitLoss(coin.id, 'USDT', wallet),
      ).thenAnswer((_) async => []);
      when(() => profit.getProfitLoss(second.id, 'USDT', wallet)).thenAnswer((
        _,
      ) async {
        if (unavailable) throw StateError('synthetic provider unavailable');
        return [];
      });
      final bloc = AssetOverviewBloc(
        profit,
        InvestmentRepository(profitLossRepository: profit),
        sdk,
      );
      addTearDown(bloc.close);
      Future<void> load(bool failing) async {
        unavailable = failing;
        final result = bloc.stream.firstWhere(
          (s) => s is PortfolioAssetsOverviewLoadSuccess,
        );
        bloc.add(
          PortfolioAssetsOverviewLoadRequested(
            coins: [coin, second],
            walletId: wallet,
          ),
        );
        await result.timeout(const Duration(seconds: 2));
      }

      await load(false);
      verify(() => profit.getProfitLoss(coin.id, 'USDT', wallet)).called(1);
      await load(true);
      final partial = bloc.state as PortfolioAssetsOverviewLoadSuccess;
      expect(partial.selectedAssetIds, [coin.id.id]);
      expect(partial.requestedAssetCount, 2);
      await load(false);
      expect(
        (bloc.state as PortfolioAssetsOverviewLoadSuccess)
            .totalInvestment
            .value,
        0,
      );
      when(
        () => profit.getProfitLoss(coin.id, 'USDT', wallet),
      ).thenThrow(StateError('synthetic unavailable'));
      unavailable = true;
      final failure = bloc.stream.firstWhere(
        (s) => s is AssetOverviewLoadFailure,
      );
      bloc.add(
        PortfolioAssetsOverviewLoadRequested(
          coins: [coin, second],
          walletId: wallet,
        ),
      );
      await failure.timeout(const Duration(seconds: 2));
    },
  );

  test('cancel wakes a periodic wait immediately', () async {
    final scope = ReadRequestScope();
    final waiting = expectLater(
      scope.wait(const Duration(hours: 1)),
      throwsA(isA<StaleReadRequest>()),
    );
    scope.cancel();
    await waiting.timeout(const Duration(seconds: 1));
  });

  test('profit/loss clear stops a pending activation read', () async {
    final sdk = _Sdk();
    final active = _Active();
    final pending = Completer<Set<AssetId>>();
    final started = Completer<void>();
    when(() => sdk.activatedAssetsCache).thenReturn(active);
    when(() => active.getActivatedAssetIds()).thenAnswer((_) {
      started.complete();
      return pending.future;
    });
    final profit = _Profit();
    final bloc = ProfitLossBloc(profit, sdk);
    addTearDown(bloc.close);
    bloc.add(
      ProfitLossPortfolioChartLoadRequested(
        coins: [coin],
        fiatCoinId: 'USDT',
        selectedPeriod: const Duration(hours: 1),
        walletId: wallet,
      ),
    );
    await started.future;
    bloc.add(const ProfitLossPortfolioChartClearRequested());
    await Future<void>.delayed(Duration.zero);
    pending.complete({coin.id});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bloc.state, isA<ProfitLossInitial>());
    verifyZeroInteractions(profit);
  });

  for (final providerFails in [true, false]) {
    test(
      'empty cached P&L awaits fresh history (failure: $providerFails)',
      () async {
        final sdk = _Sdk();
        final active = _Active();
        final auth = _Auth();
        final profit = _Profit();
        when(() => sdk.activatedAssetsCache).thenReturn(active);
        when(
          () => active.getActivatedAssetIds(),
        ).thenAnswer((_) async => {coin.id});
        when(() => sdk.auth).thenReturn(auth);
        when(() => auth.isSignedIn()).thenAnswer((_) async => true);
        when(
          () => sdk.waitForEnabledAssetsToPassThreshold({coin.id}),
        ).thenAnswer((_) async => true);
        when(
          () => profit.getProfitLoss(coin.id, 'USDT', wallet),
        ).thenAnswer((_) async => []);
        final started = Completer<void>();
        final fresh = Completer<List<ProfitLoss>>();
        when(
          () => profit.getProfitLoss(coin.id, 'USDT', wallet, useCache: false),
        ).thenAnswer((_) {
          started.complete();
          return fresh.future;
        });
        final bloc = ProfitLossBloc(profit, sdk);
        addTearDown(bloc.close);
        bloc.add(
          ProfitLossPortfolioChartLoadRequested(
            coins: [coin],
            fiatCoinId: 'USDT',
            selectedPeriod: const Duration(hours: 1),
            walletId: wallet,
          ),
        );
        await started.future.timeout(const Duration(seconds: 3));
        final provisional = bloc.state;
        final result = bloc.stream.firstWhere(
          (s) =>
              s is ProfitLossLoadFailure ||
              s is PortfolioProfitLossChartLoadSuccess,
        );
        if (providerFails) {
          fresh.completeError(StateError('synthetic unavailable'));
        } else {
          fresh.complete([]);
        }
        if (providerFails) {
          expect(await result, isA<ProfitLossLoadFailure>());
        } else {
          expect(await result, isA<PortfolioProfitLossChartLoadSuccess>());
        }
        expect(provisional, isA<PortfolioProfitLossChartLoadInProgress>());
      },
    );
  }

  test('a genuine empty history is still zero investment', () async {
    final profit = _Profit();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenAnswer((_) async => []);
    expect(
      (await InvestmentRepository(
        profitLossRepository: profit,
      ).calculateTotalInvestment(wallet, [coin])).value,
      0,
    );
  });

  test('partial history failure refuses an aggregate investment', () async {
    final second = setCoin(coinAbbr: 'LTC');
    final profit = _Profit();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenAnswer((_) async => []);
    when(
      () => profit.getProfitLoss(second.id, 'USDT', wallet),
    ).thenThrow(StateError('synthetic'));
    await expectLater(
      InvestmentRepository(
        profitLossRepository: profit,
      ).calculateTotalInvestment(wallet, [coin, second]),
      throwsStateError,
    );
  });

  test('new wallet load wins even when old wallet completes later', () async {
    final profit = _Profit();
    final investment = _Investment();
    final pending = Completer<List<ProfitLoss>>();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenAnswer((_) => pending.future);
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', 'new-synthetic-wallet'),
    ).thenAnswer((_) async => []);
    when(
      () => investment.calculateTotalInvestment('new-synthetic-wallet', [coin]),
    ).thenAnswer((_) async => FiatValue.usd(10));
    final bloc = AssetOverviewBloc(profit, investment, _Sdk());
    addTearDown(bloc.close);
    final loading = bloc.stream.firstWhere(
      (s) => s is AssetOverviewLoadInProgress,
    );
    bloc.add(AssetOverviewLoadRequested(coin: coin, walletId: wallet));
    await loading;
    final loaded = bloc.stream.firstWhere((s) => s is AssetOverviewLoadSuccess);
    bloc.add(
      AssetOverviewLoadRequested(coin: coin, walletId: 'new-synthetic-wallet'),
    );
    await loaded;
    pending.complete([]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect((bloc.state as AssetOverviewLoadSuccess).totalInvestment.value, 10);
    verifyNever(() => investment.calculateTotalInvestment(wallet, [coin]));
  });

  test('close ignores an outstanding overview result', () async {
    final profit = _Profit();
    final investment = _Investment();
    final pending = Completer<List<ProfitLoss>>();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenAnswer((_) => pending.future);
    final bloc = AssetOverviewBloc(profit, investment, _Sdk());
    final loading = bloc.stream.firstWhere(
      (s) => s is AssetOverviewLoadInProgress,
    );
    bloc.add(AssetOverviewLoadRequested(coin: coin, walletId: wallet));
    await loading;
    final closing = bloc.close();
    pending.complete([]);
    await closing;
    verifyZeroInteractions(investment);
  });

  test('growth clear invalidates a pending load', () async {
    final repository = _Growth();
    final pending = Completer<bool>();
    final started = Completer<void>();
    when(() => repository.isCoinChartSupported(coin.id, 'USDT')).thenAnswer((
      _,
    ) {
      started.complete();
      return pending.future;
    });
    final sdk = _Sdk();
    final balances = _Balances();
    when(() => sdk.balances).thenReturn(balances);
    final bloc = PortfolioGrowthBloc(
      portfolioGrowthRepository: repository,
      sdk: sdk,
    );
    addTearDown(bloc.close);
    bloc.add(
      PortfolioGrowthLoadRequested(
        coins: [coin],
        fiatCoinId: 'USDT',
        selectedPeriod: const Duration(days: 1),
        walletId: wallet,
      ),
    );
    await started.future;
    bloc.add(const PortfolioGrowthClearRequested());
    await Future<void>.delayed(Duration.zero);
    expect(bloc.state, isA<PortfolioGrowthInitial>());
    // Force the outer error path without accessing any SDK or network state.

    pending.completeError(StateError('synthetic late provider failure'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(bloc.state, isA<PortfolioGrowthInitial>());
  });

  test('provider failure cannot become a successful zero investment', () async {
    final profit = _Profit();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenThrow(StateError('synthetic provider unavailable'));
    final repository = InvestmentRepository(profitLossRepository: profit);
    await expectLater(
      repository.calculateTotalInvestment(wallet, [coin]),
      throwsStateError,
    );
  });

  test(
    'completion after clear cannot restore previous wallet overview',
    () async {
      final profit = _Profit();
      final investment = _Investment();
      final pending = Completer<List<ProfitLoss>>();
      when(
        () => profit.getProfitLoss(coin.id, 'USDT', wallet),
      ).thenAnswer((_) => pending.future);
      when(
        () => investment.calculateTotalInvestment(wallet, [coin]),
      ).thenAnswer((_) async => FiatValue.usd(25));
      final bloc = AssetOverviewBloc(profit, investment, _Sdk());
      addTearDown(bloc.close);
      final loading = bloc.stream.firstWhere(
        (s) => s is AssetOverviewLoadInProgress,
      );
      bloc.add(AssetOverviewLoadRequested(coin: coin, walletId: wallet));
      await loading;
      final cleared = bloc.stream.firstWhere((s) => s is AssetOverviewInitial);
      bloc.add(const AssetOverviewClearRequested());
      await cleared;

      pending.complete([]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bloc.state, isA<AssetOverviewInitial>());
      verifyNever(() => investment.calculateTotalInvestment(wallet, [coin]));
    },
  );

  test('empty asset produces a finite zero investment percentage', () async {
    final profit = _Profit();
    final investment = _Investment();
    when(
      () => profit.getProfitLoss(coin.id, 'USDT', wallet),
    ).thenAnswer((_) async => []);
    when(
      () => investment.calculateTotalInvestment(wallet, [coin]),
    ).thenAnswer((_) async => FiatValue.usd(0));
    final bloc = AssetOverviewBloc(profit, investment, _Sdk());
    addTearDown(bloc.close);
    final loaded = bloc.stream.firstWhere((s) => s is AssetOverviewLoadSuccess);
    bloc.add(AssetOverviewLoadRequested(coin: coin, walletId: wallet));
    final state = await loaded.timeout(const Duration(seconds: 3));
    expect((state as AssetOverviewLoadSuccess).investmentReturnPercentage, 0);
  });
}
