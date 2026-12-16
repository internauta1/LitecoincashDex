part of 'portfolio_growth_bloc.dart';

sealed class PortfolioGrowthState extends Equatable {
  const PortfolioGrowthState({required this.selectedPeriod});

  final Duration selectedPeriod;

  @override
  List<Object> get props => <Object>[selectedPeriod];
}

final class PortfolioGrowthInitial extends PortfolioGrowthState {
  const PortfolioGrowthInitial()
    : super(selectedPeriod: const Duration(hours: 1));
}

final class PortfolioGrowthChartLoadSuccess extends PortfolioGrowthState {
  const PortfolioGrowthChartLoadSuccess({
    required this.portfolioGrowth,
    this.dailyValues = const {},
    this.dailyOwner = '',
    required this.percentageIncrease,
    required super.selectedPeriod,
    required this.totalBalance,
    required this.totalCoins,
    required this.coinsWithKnownBalance,
    required this.coinsWithKnownBalanceAndFiat,
    this.missingAssets = const [],
    this.savedAssets = const [],
    this.isUpdating = false,
  });

  final ChartData portfolioGrowth;
  final Map<String, Point<double>> dailyValues;
  final String dailyOwner;
  final double percentageIncrease;
  final double totalBalance;
  final int totalCoins;
  final int coinsWithKnownBalance;
  final int coinsWithKnownBalanceAndFiat;
  final List<String> missingAssets;
  final List<String> savedAssets;
  final bool isUpdating;

  @override
  List<Object> get props => <Object>[
    missingAssets,
    savedAssets,
    portfolioGrowth,
    dailyValues,
    dailyOwner,
    percentageIncrease,
    selectedPeriod,
    totalBalance,
    totalCoins,
    coinsWithKnownBalance,
    coinsWithKnownBalanceAndFiat,
    isUpdating,
  ];
}

final class GrowthChartLoadFailure extends PortfolioGrowthState {
  const GrowthChartLoadFailure({
    required this.error,
    this.issues = const [],
    this.hasResponses = false,
    required super.selectedPeriod,
    required this.totalCoins,
    required this.coinsWithKnownBalance,
    required this.coinsWithKnownBalanceAndFiat,
  });

  final List<String> issues;
  final bool hasResponses;
  final BaseError error;
  final int totalCoins;
  final int coinsWithKnownBalance;
  final int coinsWithKnownBalanceAndFiat;

  @override
  List<Object> get props => <Object>[
    issues,
    hasResponses,
    error,
    selectedPeriod,
    totalCoins,
    coinsWithKnownBalance,
    coinsWithKnownBalanceAndFiat,
  ];
}

final class PortfolioGrowthChartUnsupported extends PortfolioGrowthState {
  const PortfolioGrowthChartUnsupported({
    required Duration selectedPeriod,
    required this.totalCoins,
    required this.coinsWithKnownBalance,
    required this.coinsWithKnownBalanceAndFiat,
  }) : super(selectedPeriod: selectedPeriod);

  final int totalCoins;
  final int coinsWithKnownBalance;
  final int coinsWithKnownBalanceAndFiat;

  @override
  List<Object> get props => <Object>[
    selectedPeriod,
    totalCoins,
    coinsWithKnownBalance,
    coinsWithKnownBalanceAndFiat,
  ];
}
