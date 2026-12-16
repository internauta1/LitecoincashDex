import 'dart:math' show Point;
import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:logging/logging.dart';
import 'package:web_dex/bloc/cex_market_data/common/read_request_scope.dart';
import 'package:web_dex/bloc/cex_market_data/charts.dart';
import 'package:web_dex/bloc/cex_market_data/common/update_frequency_backoff_strategy.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_repository.dart';
import 'package:web_dex/bloc/coins_bloc/asset_coin_extension.dart';
import 'package:web_dex/mm2/mm2_api/rpc/base.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/text_error.dart';

part 'portfolio_growth_event.dart';
part 'portfolio_growth_state.dart';

class PortfolioGrowthBloc
    extends Bloc<PortfolioGrowthEvent, PortfolioGrowthState> {
  PortfolioGrowthBloc({
    required PortfolioGrowthRepository portfolioGrowthRepository,
    required KomodoDefiSdk sdk,
    UpdateFrequencyBackoffStrategy? backoffStrategy,
  }) : _sdk = sdk,
       _portfolioGrowthRepository = portfolioGrowthRepository,
       _backoffStrategy = backoffStrategy ?? UpdateFrequencyBackoffStrategy(),
       super(const PortfolioGrowthInitial()) {
    // Use the restartable transformer for period change events to avoid
    // overlapping events if the user rapidly changes the period (i.e. faster
    // than the previous event can complete).
    on<PortfolioGrowthLoadRequested>(
      _onLoadPortfolioGrowth,
      transformer: restartable(),
    );
    on<PortfolioGrowthPeriodChanged>(
      _onPortfolioGrowthPeriodChanged,
      transformer: restartable(),
    );
    on<PortfolioGrowthClearRequested>(_onClearPortfolioGrowth);
  }

  final PortfolioGrowthRepository _portfolioGrowthRepository;
  final KomodoDefiSdk _sdk;
  final _log = Logger('PortfolioGrowthBloc');
  final UpdateFrequencyBackoffStrategy _backoffStrategy;
  ReadRequestScope? _request;

  @override
  Future<void> close() {
    _request?.cancel();
    return super.close();
  }

  void _onClearPortfolioGrowth(
    PortfolioGrowthClearRequested event,
    Emitter<PortfolioGrowthState> emit,
  ) {
    _request?.cancel();
    emit(const PortfolioGrowthInitial());
  }

  void _onPortfolioGrowthPeriodChanged(
    PortfolioGrowthPeriodChanged event,
    Emitter<PortfolioGrowthState> emit,
  ) {
    final coins = event.coins.withoutTestCoins();
    final (
      int totalCoins,
      int coinsWithKnownBalance,
      int coinsWithKnownBalanceAndFiat,
    ) = _calculateCoinProgressCounters(
      coins,
    );
    final currentState = state;
    if (currentState is PortfolioGrowthChartLoadSuccess) {
      emit(
        PortfolioGrowthChartLoadSuccess(
          missingAssets: currentState.missingAssets,
          savedAssets: currentState.savedAssets,
          portfolioGrowth: currentState.portfolioGrowth,
          dailyValues: currentState.dailyValues,
          dailyOwner: currentState.dailyOwner,
          percentageIncrease:
              ChartPeriod(
                currentState.portfolioGrowth,
                event.selectedPeriod,
                end: DateTime.now(),
              ).percentage ??
              0,
          selectedPeriod: event.selectedPeriod,
          totalBalance: currentState.totalBalance,
          totalCoins: totalCoins,
          coinsWithKnownBalance: coinsWithKnownBalance,
          coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
          isUpdating: true,
        ),
      );
    } else if (currentState is GrowthChartLoadFailure) {
      emit(
        GrowthChartLoadFailure(
          issues: currentState.issues,
          hasResponses: currentState.hasResponses,
          error: currentState.error,
          selectedPeriod: event.selectedPeriod,
          totalCoins: totalCoins,
          coinsWithKnownBalance: coinsWithKnownBalance,
          coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
        ),
      );
    } else if (currentState is PortfolioGrowthChartUnsupported) {
      emit(
        PortfolioGrowthChartUnsupported(
          selectedPeriod: event.selectedPeriod,
          totalCoins: totalCoins,
          coinsWithKnownBalance: coinsWithKnownBalance,
          coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
        ),
      );
    } else {
      emit(const PortfolioGrowthInitial());
    }

    add(
      PortfolioGrowthLoadRequested(
        coins: coins,
        selectedPeriod: event.selectedPeriod,
        fiatCoinId: 'USDT',
        walletId: event.walletId,
      ),
    );
  }

  Future<void> _onLoadPortfolioGrowth(
    PortfolioGrowthLoadRequested event,
    Emitter<PortfolioGrowthState> emit,
  ) async {
    _request?.cancel();
    final request = _request = ReadRequestScope();
    try {
      final coins = await event.coins.filterSupportedCoins((coin) async {
        request.check();
        return _portfolioGrowthRepository.isCoinChartSupported(
          coin.id,
          event.fiatCoinId,
        );
      });
      request.check();
      final filtered = event.coins.withoutTestCoins();
      if (coins.isEmpty && filtered.length <= 1) {
        final (total, balances, prices) = _calculateCoinProgressCounters(
          filtered,
        );
        emit(
          PortfolioGrowthChartUnsupported(
            selectedPeriod: event.selectedPeriod,
            totalCoins: total,
            coinsWithKnownBalance: balances,
            coinsWithKnownBalanceAndFiat: prices,
          ),
        );
        return;
      }
      try {
        final cached = await _loadChart(coins, event, request, useCache: true);
        request.check();
        if (!emit.isDone) emit(cached);
      } catch (_) {
        request.check();
        // Missing cached data is retried through the authoritative read below.
      }
      request.check();
      await filtered.waitForActivationThreshold(_sdk);
      request.check();
      final fresh = await _loadChart(coins, event, request, useCache: false);
      request.check();
      if (!emit.isDone) emit(fresh);
    } catch (error) {
      if (request.isCancelled || emit.isDone) return;
      _log.warning('Growth request failed: ${chartFailureCategory(error)}');
      emit(_failure(event.selectedPeriod, event.coins));
    }
    if (request.isCancelled || emit.isDone) return;
    _backoffStrategy.reset();
    await _runPeriodicUpdates(event, emit, request);
  }

  GrowthChartLoadFailure _failure(
    Duration period,
    List<Coin> coins, [
    ChartCoverage? coverage,
  ]) {
    final (total, balances, prices) = _calculateCoinProgressCounters(coins);
    return GrowthChartLoadFailure(
      issues: coverage?.details ?? const [],
      hasResponses: coverage?.hasResponses ?? false,
      error: TextError(
        error: 'Transaction history is unavailable. Try again later.',
      ),
      selectedPeriod: period,
      totalCoins: total,
      coinsWithKnownBalance: balances,
      coinsWithKnownBalanceAndFiat: prices,
    );
  }

  Future<PortfolioGrowthState> _loadChart(
    List<Coin> coins,
    PortfolioGrowthLoadRequested event,
    ReadRequestScope request, {
    required bool useCache,
  }) async {
    final chartCoins = useCache ? coins : await coins.removeInactiveCoins(_sdk);
    request.check();
    if (chartCoins.isEmpty) throw StateError('No active chart assets');
    final coverage = ChartCoverage();
    final chartIds = chartCoins.map((coin) => coin.id).toSet();
    for (final coin in event.coins.withoutTestCoins()) {
      if (!chartIds.contains(coin.id))
        coverage.mark(coin.abbr, ChartIssue.inactive);
    }
    final ChartData chart;
    try {
      chart = await _portfolioGrowthRepository.getPortfolioGrowthChart(
        chartCoins,
        coverage: coverage,
        fiatCoinId: event.fiatCoinId,
        walletId: event.walletId,
        useCache: useCache,
      );
    } on TransactionFetchException {
      request.check();
      if (useCache) rethrow;
      return _failure(event.selectedPeriod, coins, coverage);
    }
    request.check();
    if (useCache && chart.isEmpty) {
      return state;
    }

    request.check();
    final totalBalance = chartCoins
        .where((coin) => !coverage.missing.contains(coin.abbr))
        .toList()
        .totalLastKnownUsdBalance(_sdk);

    request.check();
    final (totalCoins, coinsWithKnownBalance, coinsWithKnownBalanceAndFiat) =
        _calculateCoinProgressCounters(coins);

    return PortfolioGrowthChartLoadSuccess(
      missingAssets: coverage.details,
      savedAssets: coverage.saved,
      portfolioGrowth: chart,
      dailyOwner: event.walletId,
      dailyValues: Map.unmodifiable(coverage.dailyValues),
      percentageIncrease:
          ChartPeriod(
            chart,
            event.selectedPeriod,
            end: DateTime.now(),
          ).percentage ??
          0,
      selectedPeriod: event.selectedPeriod,
      totalBalance: totalBalance,
      totalCoins: totalCoins,
      coinsWithKnownBalance: coinsWithKnownBalance,
      coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
      isUpdating: false,
    );
  }

  /// Calculate progress counters for balances and fiat prices
  /// - totalCoins: total coins being considered (input list length)
  /// - coinsWithKnownBalance: number of coins with a known last balance
  /// - coinsWithKnownBalanceAndFiat: number of coins with a known last balance and known fiat price
  (int, int, int) _calculateCoinProgressCounters(List<Coin> coins) {
    int totalCoins = coins.length;
    int withBalance = 0;
    int withBalanceAndFiat = 0;
    for (final coin in coins) {
      final balanceKnown = _sdk.balances.lastKnown(coin.id) != null;
      if (balanceKnown) {
        withBalance++;
        final priceKnown = _sdk.marketData.priceIfKnown(coin.id) != null;
        if (priceKnown) {
          withBalanceAndFiat++;
        }
      }
    }
    return (totalCoins, withBalance, withBalanceAndFiat);
  }

  /// Run periodic updates with exponential backoff strategy
  Future<void> _runPeriodicUpdates(
    PortfolioGrowthLoadRequested event,
    Emitter<PortfolioGrowthState> emit,
    ReadRequestScope request,
  ) async {
    while (!request.isCancelled && !isClosed && !emit.isDone) {
      try {
        await request.wait(_backoffStrategy.getNextInterval());
        if (emit.isDone) return;
        final supported = await event.coins.filterSupportedCoins(
          (coin) => _portfolioGrowthRepository.isCoinChartSupported(
            coin.id,
            event.fiatCoinId,
          ),
        );
        request.check();
        final updated = await _loadChart(
          supported,
          event,
          request,
          useCache: false,
        );
        request.check();
        if (!emit.isDone) emit(updated);
      } catch (error) {
        if (request.isCancelled || emit.isDone) return;
        _log.warning('Growth update failed: ${chartFailureCategory(error)}');
        emit(_failure(event.selectedPeriod, event.coins));
      }
    }
  }
}
