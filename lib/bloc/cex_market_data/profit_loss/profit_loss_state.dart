part of 'profit_loss_bloc.dart';

sealed class ProfitLossState extends Equatable {
  const ProfitLossState({required this.selectedPeriod});

  final Duration selectedPeriod;

  @override
  List<Object> get props => [selectedPeriod];
}

final class ProfitLossInitial extends ProfitLossState {
  const ProfitLossInitial() : super(selectedPeriod: const Duration(hours: 1));
}

final class PortfolioProfitLossChartLoadInProgress extends ProfitLossState {
  const PortfolioProfitLossChartLoadInProgress({required super.selectedPeriod});
}

final class PortfolioProfitLossChartLoadSuccess extends ProfitLossState {
  const PortfolioProfitLossChartLoadSuccess({
    required this.profitLossChart,
    this.costs = const [],
    required this.totalValue,
    required this.percentageIncrease,
    required this.coins,
    required this.fiatCurrency,
    required this.walletId,
    required super.selectedPeriod,
    this.missingAssets = const [],
    this.savedAssets = const [],
    this.isUpdating = false,
  });

  final List<Point<double>> profitLossChart;
  final List<Point<double>> costs;
  final double totalValue;
  final double percentageIncrease;
  final List<Coin> coins;
  final String fiatCurrency;
  final String walletId;
  final List<String> missingAssets;
  final List<String> savedAssets;
  final bool isUpdating;

  @override
  List<Object> get props => [
    missingAssets,
    savedAssets,
    profitLossChart,
    costs,
    totalValue,
    percentageIncrease,
    coins,
    fiatCurrency,
    selectedPeriod,
    walletId,
    isUpdating,
  ];
}

final class ProfitLossLoadFailure extends ProfitLossState {
  const ProfitLossLoadFailure({
    required this.error,
    this.issues = const [],
    this.hasResponses = false,
    required super.selectedPeriod,
  });

  final List<String> issues;
  final bool hasResponses;
  final BaseError error;

  @override
  List<Object> get props => [issues, hasResponses, error, selectedPeriod];
}

final class PortfolioProfitLossChartUnsupported extends ProfitLossState {
  const PortfolioProfitLossChartUnsupported({required super.selectedPeriod});
}
