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
          portfolioGrowth: currentState.portfolioGrowth,
          percentageIncrease: currentState.percentageIncrease,
          selectedPeriod: event.selectedPeriod,
          totalBalance: currentState.totalBalance,
          totalChange24h: currentState.totalChange24h,
          percentageChange24h: currentState.percentageChange24h,
          totalCoins: totalCoins,
          coinsWithKnownBalance: coinsWithKnownBalance,
          coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
          isUpdating: true,
        ),
      );
    } else if (currentState is GrowthChartLoadFailure) {
      emit(
        GrowthChartLoadFailure(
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
        final cached = await _loadChart(
          filtered,
          event,
          request,
          useCache: true,
        );
        request.check();
        if (!emit.isDone) emit(cached);
      } catch (_) {
        request.check();
        // Missing cached data is retried through the authoritative read below.
      }
      request.check();
      await filtered.waitForActivationThreshold(_sdk);
      request.check();
      final fresh = await _loadChart(filtered, event, request, useCache: false);
      request.check();
      if (!emit.isDone) emit(fresh);
    } catch (_) {
      if (request.isCancelled || emit.isDone) return;
      _log.warning('Portfolio growth request failed');
      emit(_failure(event.selectedPeriod, event.coins));
    }
    if (request.isCancelled || emit.isDone) return;
    _backoffStrategy.reset();
    await _runPeriodicUpdates(event, emit, request);
  }

  GrowthChartLoadFailure _failure(Duration period, List<Coin> coins) {
    final (total, balances, prices) = _calculateCoinProgressCounters(coins);
    return GrowthChartLoadFailure(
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
    final chart = await _portfolioGrowthRepository.getPortfolioGrowthChart(
      chartCoins,
      fiatCoinId: event.fiatCoinId,
      walletId: event.walletId,
      useCache: useCache,
    );

    request.check();
    if (useCache && chart.isEmpty) {
      return state;
    }

    request.check();
    final totalBalance = coins.totalLastKnownUsdBalance(_sdk);
    final totalChange24h = await coins.totalChange24h(_sdk);
    request.check();
    final percentageChange24h = await coins.percentageChange24h(_sdk);

    request.check();
    final (totalCoins, coinsWithKnownBalance, coinsWithKnownBalanceAndFiat) =
        _calculateCoinProgressCounters(coins);

    return PortfolioGrowthChartLoadSuccess(
      portfolioGrowth: chart,
      percentageIncrease: chart.percentageIncrease,
      selectedPeriod: event.selectedPeriod,
      totalBalance: totalBalance,
      totalChange24h: totalChange24h.toDouble(),
      percentageChange24h: percentageChange24h.toDouble(),
      totalCoins: totalCoins,
      coinsWithKnownBalance: coinsWithKnownBalance,
      coinsWithKnownBalanceAndFiat: coinsWithKnownBalanceAndFiat,
      isUpdating: false,
    );
  }

  Future<(ChartData, List<Coin>)> _fetchPortfolioGrowthChart(
    PortfolioGrowthLoadRequested event,
    ReadRequestScope request,
  ) async {
    // Do not let transaction loading exceptions stop the periodic updates
    try {
      final supportedCoins = await event.coins.filterSupportedCoins((
        coin,
      ) async {
        request.check();
        return _portfolioGrowthRepository.isCoinChartSupported(
          coin.id,
          event.fiatCoinId,
        );
      });
      request.check();
      final coins = await supportedCoins.removeInactiveCoins(_sdk);
      request.check();
      final chart = await _portfolioGrowthRepository.getPortfolioGrowthChart(
        coins,
        fiatCoinId: event.fiatCoinId,
        walletId: event.walletId,
        useCache: false,
      );
      request.check();
      return (chart, coins);
    } catch (_) {
      request.check();
      _log.warning('Portfolio growth data is unavailable on periodic update');
      rethrow;
    }
  }

  Future<PortfolioGrowthState> _handlePortfolioGrowthUpdate(
    ChartData growthChart,
    Duration selectedPeriod,
    List<Coin> coins,
    ReadRequestScope request,
  ) async {
    request.check();
    if (growthChart.isEmpty && state is PortfolioGrowthChartLoadSuccess) {
      return state;
    }

    final percentageIncrease = growthChart.percentageIncrease;
    request.check();
    final totalBalance = coins.totalLastKnownUsdBalance(_sdk);
    final totalChange24h = await coins.totalChange24h(_sdk);
    request.check();
    final percentageChange24h = await coins.percentageChange24h(_sdk);

    request.check();
    final (totalCoins, coinsWithKnownBalance, coinsWithKnownBalanceAndFiat) =
        _calculateCoinProgressCounters(coins);

    return PortfolioGrowthChartLoadSuccess(
      portfolioGrowth: growthChart,
      percentageIncrease: percentageIncrease,
      selectedPeriod: selectedPeriod,
      totalBalance: totalBalance,
      totalChange24h: totalChange24h.toDouble(),
      percentageChange24h: percentageChange24h.toDouble(),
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
        final (chart, coins) = await _fetchPortfolioGrowthChart(event, request);
        request.check();
        final updated = await _handlePortfolioGrowthUpdate(
          chart,
          event.selectedPeriod,
          coins,
          request,
        );
        request.check();
        if (!emit.isDone) emit(updated);
      } catch (_) {
        if (request.isCancelled || emit.isDone) return;
        _log.warning('Portfolio growth data is unavailable');
        emit(_failure(event.selectedPeriod, event.coins));
      }
    }
  }
}
