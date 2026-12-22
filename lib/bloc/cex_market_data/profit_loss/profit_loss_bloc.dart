import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'dart:async';
import 'dart:math' show Point;

import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:logging/logging.dart';
import 'package:web_dex/bloc/cex_market_data/common/read_request_scope.dart';
import 'package:web_dex/bloc/cex_market_data/charts.dart';
import 'package:web_dex/bloc/cex_market_data/common/update_frequency_backoff_strategy.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart';
import 'package:web_dex/bloc/coins_bloc/asset_coin_extension.dart';
import 'package:web_dex/mm2/mm2_api/rpc/base.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/text_error.dart';
import 'package:web_dex/shared/utils/kdf_error_display.dart';

part 'profit_loss_event.dart';
part 'profit_loss_state.dart';

class ProfitLossBloc extends Bloc<ProfitLossEvent, ProfitLossState> {
  ProfitLossBloc(
    this._profitLossRepository,
    this._sdk, {
    UpdateFrequencyBackoffStrategy? backoffStrategy,
  }) : _backoffStrategy = backoffStrategy ?? UpdateFrequencyBackoffStrategy(),
       super(const ProfitLossInitial()) {
    // Use the restartable transformer for load events to avoid overlapping
    // events if the user rapidly changes the period (i.e. faster than the
    // previous event can complete).
    on<ProfitLossPortfolioChartLoadRequested>(
      _onLoadPortfolioProfitLoss,
      transformer: restartable(),
    );
    on<ProfitLossPortfolioPeriodChanged>(
      _onPortfolioPeriodChanged,
      transformer: restartable(),
    );
    on<ProfitLossPortfolioChartClearRequested>(_onClearPortfolioProfitLoss);
  }

  final ProfitLossRepository _profitLossRepository;
  final KomodoDefiSdk _sdk;

  final _log = Logger('ProfitLossBloc');
  final UpdateFrequencyBackoffStrategy _backoffStrategy;
  ReadRequestScope? _request;

  @override
  Future<void> close() {
    _request?.cancel();
    return super.close();
  }

  void _onClearPortfolioProfitLoss(
    ProfitLossPortfolioChartClearRequested event,
    Emitter<ProfitLossState> emit,
  ) {
    _request?.cancel();
    emit(const ProfitLossInitial());
  }

  Future<void> _onLoadPortfolioProfitLoss(
    ProfitLossPortfolioChartLoadRequested event,
    Emitter<ProfitLossState> emit,
  ) async {
    _request?.cancel();
    final request = _request = ReadRequestScope();
    try {
      final supportedCoins = await event.coins.filterSupportedCoins();
      request.check();
      final filteredEventCoins = event.coins.withoutTestCoins();
      final initialActiveCoins = await supportedCoins.removeInactiveCoins(_sdk);
      request.check();
      if (supportedCoins.isEmpty && filteredEventCoins.length <= 1) {
        return emit(
          PortfolioProfitLossChartUnsupported(
            selectedPeriod: event.selectedPeriod,
          ),
        );
      }

      final cached = await _getProfitLossChart(
        event,
        initialActiveCoins,
        useCache: true,
        request: request,
      );
      request.check();
      if (emit.isDone) return;
      if (cached is PortfolioProfitLossChartLoadSuccess &&
          cached.profitLossChart.isNotEmpty) {
        emit(cached);
      } else {
        emit(
          PortfolioProfitLossChartLoadInProgress(
            selectedPeriod: event.selectedPeriod,
          ),
        );
      }

      request.check();
      // Fetch the un-cached version of the chart to update the cache.
      if (supportedCoins.isNotEmpty) {
        await supportedCoins.waitForActivationThreshold(_sdk);
      }
      request.check();
      final activeCoins = await supportedCoins.removeInactiveCoins(_sdk);
      request.check();
      if (activeCoins.isEmpty) {
        throw StateError('No active assets for history');
      }
      final fresh = await _getProfitLossChart(
        event,
        activeCoins,
        useCache: false,
        request: request,
      );
      request.check();
      if (!emit.isDone) emit(fresh);
    } catch (_) {
      if (request.isCancelled || emit.isDone) return;
      _log.warning('Failed to load portfolio profit/loss');
      if (!emit.isDone) {
        emit(
          ProfitLossLoadFailure(
            error: TextError(
              error: 'Portfolio data is unavailable. Try again later.',
            ),
            selectedPeriod: event.selectedPeriod,
          ),
        );
      }
    }

    if (request.isCancelled || emit.isDone) return;
    // Reset backoff strategy for new load request
    _backoffStrategy.reset();

    // Create periodic update stream with dynamic intervals
    await _runPeriodicUpdates(event, emit, request);
  }

  Future<ProfitLossState> _getProfitLossChart(
    ProfitLossPortfolioChartLoadRequested event,
    List<Coin> coins, {
    required bool useCache,
    required ReadRequestScope request,
  }) async {
    // Do not let exceptions stop the periodic updates. Let the periodic stream
    // retry on the next failure instead of exiting.
    final coverage = ChartCoverage();
    try {
      final costs = <Point<double>>[];
      final filteredChart = await _getSortedProfitLossChartForCoins(
        costs,
        event,
        coverage,
        coins,
        useCache: useCache,
        request: request,
      );
      request.check();
      final period = ChartPeriod(
        filteredChart,
        event.selectedPeriod,
        end: DateTime.now(),
        realized: true,
      );
      return PortfolioProfitLossChartLoadSuccess(
        missingAssets: coverage.details,
        savedAssets: coverage.saved,
        profitLossChart: filteredChart,
        totalValue: period.change ?? 0,
        costs: costs,
        percentageIncrease: period.realizedReturn(costs) ?? 0,
        coins: coins,
        fiatCurrency: event.fiatCoinId,
        selectedPeriod: event.selectedPeriod,
        walletId: event.walletId,
        isUpdating: false,
      );
    } catch (error) {
      request.check();
      final incomplete = error is TransactionFetchException;
      _log.warning('Profit/loss unavailable: ${chartFailureCategory(error)}');
      return ProfitLossLoadFailure(
        issues: incomplete ? coverage.details : const [],
        hasResponses: incomplete && coverage.hasResponses,
        error: TextError(
          error: 'Transaction history is unavailable. Try again later.',
        ),
        selectedPeriod: event.selectedPeriod,
      );
    }
  }

  Future<void> _onPortfolioPeriodChanged(
    ProfitLossPortfolioPeriodChanged event,
    Emitter<ProfitLossState> emit,
  ) async {
    final eventState = state;
    if (eventState is! PortfolioProfitLossChartLoadSuccess) {
      return emit(
        PortfolioProfitLossChartLoadInProgress(
          selectedPeriod: event.selectedPeriod,
        ),
      );
    }

    final period = ChartPeriod(
      eventState.profitLossChart,
      event.selectedPeriod,
      end: DateTime.now(),
      realized: true,
    );
    emit(
      PortfolioProfitLossChartLoadSuccess(
        missingAssets: eventState.missingAssets,
        savedAssets: eventState.savedAssets,
        profitLossChart: eventState.profitLossChart,
        totalValue: period.change ?? 0,
        costs: eventState.costs,
        percentageIncrease: period.realizedReturn(eventState.costs) ?? 0,
        coins: eventState.coins,
        fiatCurrency: eventState.fiatCurrency,
        walletId: eventState.walletId,
        selectedPeriod: event.selectedPeriod,
        isUpdating: true,
      ),
    );

    add(
      ProfitLossPortfolioChartLoadRequested(
        coins: eventState.coins,
        fiatCoinId: eventState.fiatCurrency,
        selectedPeriod: event.selectedPeriod,
        walletId: eventState.walletId,
      ),
    );
  }

  Future<ChartData> _getSortedProfitLossChartForCoins(
    ChartData costs,
    ProfitLossPortfolioChartLoadRequested event,
    ChartCoverage coverage,
    List<Coin> coins, {
    bool useCache = true,
    required ReadRequestScope request,
  }) async {
    final signedIn = await _sdk.auth.isSignedIn();
    request.check();
    if (!signedIn) {
      _log.warning('Error loading profit/loss chart: User is not signed in');
      throw StateError('A signed-in user is required for history');
    }

    final supportedCoins = await coins.filterSupportedCoins();
    request.check();
    if (supportedCoins.isEmpty) {
      _log.warning('No supported coins to load profit/loss chart for');
      return ChartData.empty();
    }
    final activeCoins = await supportedCoins.removeInactiveCoins(_sdk);
    request.check();
    if (activeCoins.isEmpty) {
      throw StateError('No active assets for history');
    }
    final activeIds = activeCoins.map((coin) => coin.id).toSet();
    for (final coin in event.coins.withoutTestCoins()) {
      if (!activeIds.contains(coin.id)) {
        coverage.mark(coin.abbr, ChartIssue.inactive);
      }
    }
    final chartsList = await Future.wait(
      activeCoins.map((coin) async {
        // An unavailable component must not look like a complete empty chart.
        try {
          final profitLosses = await (() async {
            if (useCache) {
              final saved = await _profitLossRepository.recentChart(
                coin.id,
                event.fiatCoinId,
                event.walletId,
              );
              if (saved == null) throw ChartIssue.cache;
              coverage.recordSaved(coin.abbr);
              return saved;
            }
            try {
              return await _profitLossRepository.getProfitLoss(
                coin.id,
                event.fiatCoinId,
                event.walletId,
                useCache: false,
              );
            } catch (error) {
              request.check();
              if (!(error is TransactionFetchException &&
                      allowSavedHistory(error)) &&
                  error != ChartIssue.history &&
                  error != ChartIssue.noSource &&
                  error != ChartIssue.prices) {
                rethrow;
              }
              final saved = await _profitLossRepository.recentChart(
                coin.id,
                event.fiatCoinId,
                event.walletId,
              );
              if (saved == null) rethrow;
              coverage.recordSaved(coin.abbr);
              return saved;
            }
          })();
          request.check();
          coverage.complete();
          costs.addAll(profitLosses.disposalCosts());
          final firstNonZeroProfitLossIndex = profitLosses.indexWhere(
            (element) => element.myBalanceChange < 0 || element.profitLoss != 0,
          );
          if (firstNonZeroProfitLossIndex == -1) {
            _log.info('No non-zero profit/loss data found for ${coin.abbr}');
            return ChartData.empty();
          }

          final nonZeroProfitLosses = profitLosses.sublist(
            firstNonZeroProfitLossIndex > 0
                ? firstNonZeroProfitLossIndex - 1
                : 0,
          );
          return nonZeroProfitLosses.toChartData();
        } on ChartIssue catch (issue) {
          request.check();
          coverage.mark(coin.abbr, issue);
          return ChartData.empty();
        } on TransactionFetchException catch (error) {
          request.check();
          coverage.miss(coin.abbr, error);
          return ChartData.empty();
        } catch (error) {
          request.check();
          if (coverage.recordDataFailure(coin.abbr, error)) {
            return ChartData.empty();
          }
          _log.warning('Profit series failed: ${chartFailureCategory(error)}');
          rethrow;
        }
      }),
    );

    request.check();
    chartsList.removeWhere((element) => element.isEmpty);
    coverage.check(chartsList.isNotEmpty);
    if (chartsList.isEmpty) return ChartData.empty();
    return mergeRunningTotals(chartsList);
  }

  /// Run periodic updates with exponential backoff strategy
  bool _isStalePeriodicUpdate(Duration selectedPeriod, {String? stage}) {
    if (state.selectedPeriod == selectedPeriod) {
      return false;
    }

    final stageInfo = stage == null ? '' : ' ($stage)';
    _log.fine(
      'Skipping stale profit/loss periodic update$stageInfo: '
      '$selectedPeriod -> ${state.selectedPeriod}.',
    );
    return true;
  }

  Future<void> _runPeriodicUpdates(
    ProfitLossPortfolioChartLoadRequested event,
    Emitter<ProfitLossState> emit,
    ReadRequestScope request,
  ) async {
    while (true) {
      if (request.isCancelled || isClosed || emit.isDone) {
        _log.fine('Stopping profit/loss periodic updates: bloc closed.');
        break;
      }
      if (_isStalePeriodicUpdate(event.selectedPeriod, stage: 'loop-start')) {
        break;
      }
      try {
        await request.wait(_backoffStrategy.getNextInterval());

        if (request.isCancelled || isClosed || emit.isDone) {
          _log.fine(
            'Skipping profit/loss periodic update: bloc closed during delay.',
          );
          break;
        }
        if (_isStalePeriodicUpdate(event.selectedPeriod, stage: 'post-delay')) {
          break;
        }

        final supportedCoins = await event.coins.filterSupportedCoins();
        request.check();
        final activeCoins = await supportedCoins.removeInactiveCoins(_sdk);
        request.check();
        if (_isStalePeriodicUpdate(event.selectedPeriod, stage: 'pre-fetch')) {
          break;
        }
        final updatedChartState = await _getProfitLossChart(
          event,
          activeCoins,
          useCache: false,
          request: request,
        );
        if (_isStalePeriodicUpdate(event.selectedPeriod, stage: 'pre-emit')) {
          break;
        }
        request.check();
        if (!emit.isDone) emit(updatedChartState);
      } catch (error, stackTrace) {
        if (request.isCancelled || emit.isDone) return;
        if (_isStalePeriodicUpdate(event.selectedPeriod, stage: 'error')) {
          break;
        }
        _log.shout('Failed to load portfolio profit/loss', error, stackTrace);
        emit(
          ProfitLossLoadFailure(
            error: TextError(
              error: formatKdfUserFacingError(error),
              technicalDetails: extractKdfTechnicalDetails(error),
            ),
            selectedPeriod: event.selectedPeriod,
          ),
        );
      }
    }
  }
}
