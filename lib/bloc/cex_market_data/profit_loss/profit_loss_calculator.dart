import 'package:web_dex/bloc/cex_market_data/common/daily_usd_prices.dart';
import 'package:decimal/decimal.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_coverage.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/extensions/profit_loss_transaction_extension.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/price_stamped_transaction.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';

class ProfitLossCalculator {
  ProfitLossCalculator(this._sdk);

  final KomodoDefiSdk _sdk;

  /// Get the running profit/loss for a coin based on the transactions.
  /// ProfitLoss = Proceeds - CostBasis
  /// CostBasis = Sum of the fiat price of the coin amount received (bought)
  /// Proceeds = Sum of the fiat price of the coin amount spent (sold)
  ///
  /// [transactions] is the list of transactions.
  /// [coinId] is the id of the coin, generally the coin ticker. Eg: 'BTC'.
  /// [fiatCoinId] is id of the fiat currency tether to convert the [coinId] to.
  /// E.g. 'USDT'. This can be any supported coin id, but the idea is to convert
  /// the coin to a fiat currency to calculate the profit/loss in fiat.
  ///
  /// Returns the list of [ProfitLoss] for the coin.
  Future<List<ProfitLoss>> getProfitFromTransactions(
    List<Transaction> transactions, {
    required AssetId coinId,
    required String fiatCoinId,
  }) async {
    if (transactions.isEmpty) {
      return <ProfitLoss>[];
    }

    transactions = List.of(transactions)
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    final todayAtMidnight = _getDateAtMidnight(DateTime.now());
    final transactionDates = _getTransactionDates(transactions);
    final coinUsdPrices = await DailyUsdPrices.shared.read(
      ticker: coinId.id,
      paprikaId: coinId.symbol.coinPaprikaId,
      currency: fiatCoinId,
      dates: transactionDates,
      primary: () => ChartPriceQueue.forSdk(
        _sdk,
      ).read(() => _sdk.marketData.fiatPriceHistory(coinId, transactionDates)),
    );
    final currentPrice =
        coinUsdPrices[todayAtMidnight] ?? coinUsdPrices.values.last;
    final priceStampedTransactions = _priceStampTransactions(
      transactions,
      coinUsdPrices,
    );

    return _calculateProfitLosses(priceStampedTransactions, currentPrice);
  }

  List<UsdPriceStampedTransaction> _priceStampTransactions(
    List<Transaction> transactions,
    Map<DateTime, Decimal> usdPrices,
  ) {
    return transactions.map((transaction) {
      final DateTime midnightDate = _getDateAtMidnight(transaction.timestamp);
      final Decimal? usdPrice = usdPrices[midnightDate];
      if (usdPrice == null) throw ChartIssue.prices;
      return UsdPriceStampedTransaction(transaction, usdPrice.toDouble());
    }).toList();
  }

  List<DateTime> _getTransactionDates(List<Transaction> transactions) {
    return {
      for (final tx in transactions) _getDateAtMidnight(tx.timestamp),
      _getDateAtMidnight(DateTime.now()),
    }.toList();
  }

  DateTime _getDateAtMidnight(DateTime date) {
    final utcDate = date.toUtc();
    return DateTime.utc(utcDate.year, utcDate.month, utcDate.day);
  }

  List<ProfitLoss> _calculateProfitLosses(
    List<UsdPriceStampedTransaction> transactions,
    Decimal currentPrice,
  ) {
    var state = _ProfitLossState();
    final profitLosses = <ProfitLoss>[];

    for (final transaction in transactions) {
      if (transaction.totalAmountAsDouble == 0) continue;

      if (transaction.amount.toDouble() > 0) {
        state = _processBuyTransaction(state, transaction);
      } else {
        state = _processSellTransaction(state, transaction);
      }

      final runningProfitLoss = _calculateProfitLoss(state, currentPrice);
      profitLosses.add(
        ProfitLoss.fromTransaction(
          transaction,
          transaction.fiatValue,
          runningProfitLoss,
        ),
      );
    }

    return profitLosses;
  }

  _ProfitLossState _processBuyTransaction(
    _ProfitLossState state,
    UsdPriceStampedTransaction transaction,
  ) {
    final newHolding = (
      holdings: transaction.amount,
      price: transaction.priceUsd,
    );
    return _ProfitLossState(
      holdings: [...state.holdings, newHolding],
      realizedProfitLoss: state.realizedProfitLoss,
      totalInvestment: state.totalInvestment + transaction.balanceChangeUsd,
      currentHoldings: state.currentHoldings + transaction.amount.toDouble(),
    );
  }

  _ProfitLossState _processSellTransaction(
    _ProfitLossState state,
    UsdPriceStampedTransaction transaction,
  ) {
    var remaining = transaction.amount.abs();
    var costBasis = 0.0;
    final newHoldings = [...state.holdings];
    while (remaining > Decimal.zero) {
      if (newHoldings.isEmpty) throw ChartIssue.lots;
      final lot = newHoldings.first;
      final used = lot.holdings <= remaining ? lot.holdings : remaining;
      costBasis += used.toDouble() * lot.price;
      remaining -= used;
      if (used == lot.holdings) {
        newHoldings.removeAt(0);
      } else {
        newHoldings[0] = (holdings: lot.holdings - used, price: lot.price);
      }
    }

    final double saleProceeds = transaction.balanceChangeUsd.abs();
    final double newRealizedProfitLoss =
        state.realizedProfitLoss + (saleProceeds - costBasis);

    // Balance change is negative for a sale, so subtract the abs value (
    // or add the positive value) to get the new holdings.
    final double newCurrentHoldings =
        state.currentHoldings - transaction.amount.toDouble().abs();
    final double newTotalInvestment = state.totalInvestment - costBasis;

    return _ProfitLossState(
      holdings: newHoldings,
      realizedProfitLoss: newRealizedProfitLoss,
      totalInvestment: newTotalInvestment,
      currentHoldings: newCurrentHoldings,
    );
  }

  double _calculateProfitLoss(_ProfitLossState state, Decimal currentPrice) {
    final currentValue = state.currentHoldings * currentPrice.toDouble();
    final unrealizedProfitLoss = currentValue - state.totalInvestment;
    return state.realizedProfitLoss + unrealizedProfitLoss;
  }
}

class RealisedProfitLossCalculator extends ProfitLossCalculator {
  RealisedProfitLossCalculator(super._sdk);

  @override
  double _calculateProfitLoss(_ProfitLossState state, Decimal currentPrice) {
    return state.realizedProfitLoss;
  }
}

class UnRealisedProfitLossCalculator extends ProfitLossCalculator {
  UnRealisedProfitLossCalculator(super._sdk);

  @override
  double _calculateProfitLoss(_ProfitLossState state, Decimal currentPrice) {
    final currentValue = state.currentHoldings * currentPrice.toDouble();
    final unrealizedProfitLoss = currentValue - state.totalInvestment;
    return unrealizedProfitLoss;
  }
}

class _ProfitLossState {
  _ProfitLossState({
    List<({Decimal holdings, double price})>? holdings,
    this.realizedProfitLoss = 0.0,
    this.totalInvestment = 0.0,
    this.currentHoldings = 0.0,
  }) : holdings = holdings ?? [];
  final List<({Decimal holdings, double price})> holdings;
  final double realizedProfitLoss;
  final double totalInvestment;
  final double currentHoldings;
}
