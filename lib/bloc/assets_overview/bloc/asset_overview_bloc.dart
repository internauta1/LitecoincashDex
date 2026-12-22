import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:logging/logging.dart';
import 'package:web_dex/bloc/cex_market_data/common/read_request_scope.dart';
import 'package:web_dex/bloc/assets_overview/investment_repository.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/fiat_value.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart';
import 'package:web_dex/bloc/coins_bloc/asset_coin_extension.dart';
import 'package:web_dex/model/coin.dart';

part 'asset_overview_event.dart';
part 'asset_overview_state.dart';

class AssetOverviewBloc extends Bloc<AssetOverviewEvent, AssetOverviewState> {
  AssetOverviewBloc(
    this._profitLossRepository,
    this._investmentRepository,
    this._sdk,
  ) : super(const AssetOverviewInitial()) {
    on<AssetOverviewLoadRequested>(_onLoad);
    on<AssetOverviewClearRequested>(_onClear);
    on<PortfolioAssetsOverviewLoadRequested>(_onLoadPortfolio);
    on<AssetOverviewSubscriptionRequested>(_onSubscribe);
    on<PortfolioAssetsOverviewSubscriptionRequested>(_onSubscribePortfolio);
    on<AssetOverviewUnsubscriptionRequested>(_onUnsubscribe);
    on<PortfolioAssetsOverviewUnsubscriptionRequested>(_onUnsubscribePortfolio);
  }

  final ProfitLossRepository _profitLossRepository;
  final InvestmentRepository _investmentRepository;
  final KomodoDefiSdk _sdk;
  final _log = Logger('AssetOverviewBloc');
  Timer? _updateTimer;
  ReadRequestScope? _request;
  ReadRequestScope? _portfolioLoad;

  ReadRequestScope _beginRequest() {
    _request?.cancel();
    return _request = ReadRequestScope();
  }

  Future<void> _onLoad(
    AssetOverviewLoadRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    final request = _beginRequest();
    emit(const AssetOverviewLoadInProgress());

    try {
      final profitLosses = await _profitLossRepository.getProfitLoss(
        event.coin.id,
        'USDT',
        event.walletId,
      );

      request.check();
      final totalInvestment = await _investmentRepository
          .calculateTotalInvestment(event.walletId, [event.coin]);

      request.check();
      final profitAmount = profitLosses.lastOrNull?.profitLoss ?? 0.0;
      // The percent which the user has gained or lost on their investment
      final investmentReturnPercentage = _calculateInvestmentReturnPercentage(
        profitAmount,
        totalInvestment,
      );

      emit(
        AssetOverviewLoadSuccess(
          totalInvestment: totalInvestment,
          // TODO! Get current coin value
          // totalValue: profitAmount,
          totalValue: totalInvestment,
          profitAmount: FiatValue.usd(profitAmount),
          investmentReturnPercentage: investmentReturnPercentage,
        ),
      );
    } catch (_) {
      if (request.isCancelled || emit.isDone) return;
      _log.warning('Asset overview is unavailable');
      emit(
        const AssetOverviewLoadFailure(
          error: 'Portfolio data is unavailable. Try again later.',
        ),
      );
    }
  }

  Future<void> _onClear(
    AssetOverviewClearRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    _request?.cancel();
    emit(const AssetOverviewInitial());
    _updateTimer?.cancel();
    _updateTimer = null;
  }

  Future<void> _onLoadPortfolio(
    PortfolioAssetsOverviewLoadRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    final request = _beginRequest();
    _portfolioLoad = request;
    try {
      if (event.coins.isEmpty) {
        throw StateError('No coins for portfolio overview');
      }

      final supportedCoins = await event.coins.filterSupportedCoins();
      request.check();
      if (supportedCoins.isEmpty) {
        throw StateError('No supported coins for portfolio overview');
      }

      await supportedCoins.waitForActivationThreshold(_sdk);

      request.check();
      final activeCoins = await supportedCoins.removeInactiveCoins(_sdk);
      request.check();
      if (activeCoins.isEmpty) {
        throw StateError('No active coins for portfolio overview');
      }

      final results = await Future.wait(
        activeCoins.map((coin) async {
          try {
            final history = await _profitLossRepository.getProfitLoss(
              coin.id,
              'USDT',
              event.walletId,
            );
            return (asset: coin.id.id, history: history);
          } catch (_) {
            return null;
          }
        }),
      );
      request.check();
      final available = results.nonNulls.toList();
      if (available.isEmpty) {
        throw StateError('No portfolio histories available');
      }
      final activeIds = activeCoins.map((coin) => coin.id).toSet();
      final profitLosses = available.map((row) => row.history).toList();
      final totalInvestment = InvestmentRepository.investmentFromHistories(
        profitLosses,
      );
      final profitAmount = profitLosses.fold(0.0, (sum, item) {
        return sum + (item.lastOrNull?.profitLoss ?? 0.0);
      });

      final double? portfolioInvestmentReturnPercentage =
          _calculateInvestmentReturnPercentage(profitAmount, totalInvestment);
      // Total profit / total purchase amount
      final assetPortionPercentages = _calculateAssetPortionPercentages(
        profitLosses,
        profitAmount,
      );

      emit(
        PortfolioAssetsOverviewLoadSuccess(
          selectedAssetIds: available.map((row) => row.asset).toList(),
          requestedAssetCount: supportedCoins.length,
          testAssetIds: [
            for (final coin in event.coins)
              if (coin.isTestCoin) coin.id.id,
          ],
          inactiveAssetIds: [
            for (final coin in supportedCoins)
              if (!activeIds.contains(coin.id)) coin.id.id,
          ],
          unavailableAssetIds: [
            for (final (i, coin) in activeCoins.indexed)
              if (results[i] == null) coin.id.id,
          ],
          assetPortionPercentages: assetPortionPercentages,
          totalInvestment: totalInvestment,
          totalValue: FiatValue.usd(profitAmount),
          profitAmount: FiatValue.usd(profitAmount),
          profitIncreasePercentage: portfolioInvestmentReturnPercentage,
        ),
      );
    } catch (_) {
      if (request.isCancelled || emit.isDone) return;
      _log.warning('Portfolio overview is unavailable');
      emit(
        const AssetOverviewLoadFailure(
          error: 'Portfolio data is unavailable. Try again later.',
        ),
      );
    } finally {
      if (identical(_portfolioLoad, request)) _portfolioLoad = null;
    }
  }

  double? _calculateInvestmentReturnPercentage(
    double profitAmount,
    FiatValue totalInvestment,
  ) {
    if (!profitAmount.isFinite || !totalInvestment.value.isFinite) return null;
    if (totalInvestment.value == 0) return profitAmount == 0 ? 0.0 : null;

    final portfolioInvestmentReturnPercentage =
        (profitAmount / totalInvestment.value) * 100;
    return portfolioInvestmentReturnPercentage.isFinite
        ? portfolioInvestmentReturnPercentage
        : null;
  }

  Future<void> _onSubscribe(
    AssetOverviewSubscriptionRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    add(AssetOverviewLoadRequested(coin: event.coin, walletId: event.walletId));

    _request?.cancel();
    _updateTimer?.cancel();
    _updateTimer = Timer.periodic(event.updateFrequency, (_) {
      add(
        AssetOverviewLoadRequested(coin: event.coin, walletId: event.walletId),
      );
    });
  }

  Future<void> _onSubscribePortfolio(
    PortfolioAssetsOverviewSubscriptionRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    add(
      PortfolioAssetsOverviewLoadRequested(
        coins: event.coins,
        walletId: event.walletId,
      ),
    );

    _request?.cancel();
    _updateTimer?.cancel();
    _updateTimer = Timer.periodic(event.updateFrequency, (_) {
      if (_portfolioLoad?.isCancelled == false) return;
      add(
        PortfolioAssetsOverviewLoadRequested(
          coins: event.coins,
          walletId: event.walletId,
        ),
      );
    });
  }

  Future<void> _onUnsubscribe(
    AssetOverviewUnsubscriptionRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    _request?.cancel();
    _updateTimer?.cancel();
    _updateTimer = null;
  }

  Future<void> _onUnsubscribePortfolio(
    PortfolioAssetsOverviewUnsubscriptionRequested event,
    Emitter<AssetOverviewState> emit,
  ) async {
    _request?.cancel();
    _updateTimer?.cancel();
    _updateTimer = null;
  }

  double _calculatePercentageIncrease(List<ProfitLoss> profitLosses) {
    if (profitLosses.length < 2) return 0.0;

    final oldestValue = profitLosses.first.fiatPrice.value;
    final newestValue = profitLosses.last.fiatPrice.value;

    if (oldestValue == 0) return 0.0;

    if (oldestValue < 0 && newestValue >= 0) {
      final double totalChange = newestValue + oldestValue.abs();
      return (totalChange / oldestValue.abs()) * 100;
    } else {
      return ((newestValue - oldestValue) / oldestValue.abs()) * 100;
    }
  }

  Map<String, double> _calculateAssetPortionPercentages(
    List<List<ProfitLoss>> profitLosses,
    double totalProfit,
  ) {
    final Map<String, double> assetPortionPercentages = {};

    if (totalProfit == 0 || !totalProfit.isFinite) {
      return assetPortionPercentages;
    }

    for (final coinProfitLosses in profitLosses) {
      if (coinProfitLosses.isNotEmpty) {
        final coinId = coinProfitLosses.first.coin;
        final coinTotalProfit = _calculatePercentageIncrease(coinProfitLosses);
        assetPortionPercentages[coinId] = (coinTotalProfit / totalProfit) * 100;
      }
    }

    return assetPortionPercentages;
  }

  @override
  Future<void> close() {
    _request?.cancel();
    _updateTimer?.cancel();
    return super.close();
  }
}
