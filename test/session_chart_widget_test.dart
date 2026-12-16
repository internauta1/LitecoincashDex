import 'dart:math';
import 'package:komodo_ui_kit/komodo_ui_kit.dart'
    show MarketChartHeaderControls;
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_bloc.dart';
import 'package:web_dex/views/wallet/coin_details/coin_details_info/charts/portfolio_profit_loss_chart.dart';
import 'package:web_dex/bloc/cex_market_data/common/session_portfolio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:app_theme/app_theme.dart';
import 'package:dragon_charts_flutter/dragon_charts_flutter.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_bloc.dart';
import 'package:web_dex/views/wallet/coin_details/coin_details_info/charts/portfolio_growth_chart.dart';
import '../test_units/tests/utils/test_util.dart';

class _Growth extends Mock implements PortfolioGrowthBloc {}

class _Profit extends Mock implements ProfitLossBloc {}

void main() {
  testWidgets('flat ledger shows zero change on a visible axis', (
    tester,
  ) async {
    final bloc = _Profit();
    final coins = [setCoin(coinAbbr: 'LCC'), setCoin(coinAbbr: 'BTC')];
    final before = DateTime.now()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch
        .toDouble();
    when(() => bloc.state).thenReturn(
      PortfolioProfitLossChartLoadSuccess(
        profitLossChart: [Point(before, -4.16)],
        totalValue: 0,
        percentageIncrease: 0,
        coins: coins,
        fiatCurrency: 'USDT',
        walletId: 'fixture',
        selectedPeriod: const Duration(days: 1),
      ),
    );
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: SizedBox(
            height: 340,
            child: BlocProvider<ProfitLossBloc>.value(
              value: bloc,
              child: PortfolioProfitLossChart(initialCoins: coins),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final line = tester.widget<LineChart>(find.byType(LineChart));
    final axis = line.elements.whereType<ChartAxisLabels>().firstWhere(
      (a) => a.isVertical,
    );
    expect(axis.count, 4);
    expect(line.elements.whereType<ChartGridLines>().single.count, axis.count);
    expect(
      [
        for (var i = 0; i <= axis.count; i++)
          axis.labelBuilder(0.02 - i * 0.04 / axis.count),
      ],
      [r'$0.02', r'$0.01', r'$0.00', r'-$0.01', r'-$0.02'],
    );
    expect(axis.labelBuilder(-0.0000001), r'$0.00');
    expect(line.rangeExtent.min, lessThan(0));
    expect(line.rangeExtent.max, greaterThan(0));
    expect(
      line.elements.whereType<ChartDataSeries>().single.data.map((p) => p.y),
      [0, 0],
    );
    expect(
      tester
          .widget<MarketChartHeaderControls>(
            find.byType(MarketChartHeaderControls),
          )
          .percentageIncrease,
      equals(0.0),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('realized loss is measured against disposed cost', (
    tester,
  ) async {
    final bloc = _Profit();
    final coins = [setCoin(coinAbbr: 'BTC'), setCoin(coinAbbr: 'LTC')];
    final end = DateTime.now().millisecondsSinceEpoch.toDouble();
    when(() => bloc.state).thenReturn(
      PortfolioProfitLossChartLoadSuccess(
        profitLossChart: [Point(end - 86400000, 0), Point(end - 60000, -0.64)],
        costs: [Point(end - 60000, 32)],
        totalValue: -0.64,
        percentageIncrease: -2,
        coins: coins,
        fiatCurrency: 'USDT',
        walletId: 'fixture',
        selectedPeriod: const Duration(days: 365),
      ),
    );
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: SizedBox(
            height: 340,
            child: BlocProvider<ProfitLossBloc>.value(
              value: bloc,
              child: PortfolioProfitLossChart(initialCoins: coins),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketChartHeaderControls>(
            find.byType(MarketChartHeaderControls),
          )
          .percentageIncrease,
      closeTo(-2, 1e-8),
    );
    expect(find.textContaining('Estimated FIFO cost:'), findsOneWidget);
    expect(find.textContaining('32.00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('cached flat hour shows neutral activity', (tester) async {
    final bloc = _Profit();
    final coins = [setCoin(coinAbbr: 'BTC'), setCoin(coinAbbr: 'LTC')];
    final end = DateTime.now().millisecondsSinceEpoch.toDouble();
    when(() => bloc.state).thenReturn(
      PortfolioProfitLossChartLoadSuccess(
        profitLossChart: [Point(end - 86400000, 118.70)],
        costs: [Point(end - 86400000, 32)],
        savedAssets: const ['BTC'],
        totalValue: 0,
        percentageIncrease: 0,
        coins: coins,
        fiatCurrency: 'USDT',
        walletId: 'fixture',
        selectedPeriod: const Duration(hours: 1),
      ),
    );
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: SizedBox(
            height: 340,
            child: BlocProvider<ProfitLossBloc>.value(
              value: bloc,
              child: PortfolioProfitLossChart(initialCoins: coins),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketChartHeaderControls>(
            find.byType(MarketChartHeaderControls),
          )
          .percentageIncrease,
      equals(0.0),
    );
    expect(
      find.textContaining('No outgoing transactions in saved history'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('funded change is labelled with its actual start', (
    tester,
  ) async {
    final bloc = _Growth();
    final coins = [setCoin(coinAbbr: 'BTC'), setCoin(coinAbbr: 'LTC')];
    final end = DateTime.now().millisecondsSinceEpoch.toDouble();
    when(() => bloc.state).thenReturn(
      PortfolioGrowthChartLoadSuccess(
        portfolioGrowth: [
          Point(end - 86400000 * 5, 0),
          Point(end - 86400000 * 2, 150),
          Point(end, 146.40),
        ],
        percentageIncrease: 0,
        totalBalance: 146.40,
        totalCoins: 2,
        coinsWithKnownBalance: 2,
        coinsWithKnownBalanceAndFiat: 2,
        selectedPeriod: const Duration(days: 30),
      ),
    );
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: SizedBox(
            height: 340,
            child: BlocProvider<PortfolioGrowthBloc>.value(
              value: bloc,
              child: PortfolioGrowthChart(initialCoins: coins),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketChartHeaderControls>(
            find.byType(MarketChartHeaderControls),
          )
          .percentageIncrease,
      closeTo(-2.4, 1e-8),
    );
    expect(find.textContaining('first positive value'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('partial cached portfolio hides unreliable percentage', (
    tester,
  ) async {
    final bloc = _Growth();
    final coins = [setCoin(coinAbbr: 'LCC'), setCoin(coinAbbr: 'BTC')];
    final end = DateTime.now().millisecondsSinceEpoch.toDouble();
    when(() => bloc.state).thenReturn(
      PortfolioGrowthChartLoadSuccess(
        portfolioGrowth: [Point(end - 86400000, 4985.2), Point(end, 533.92)],
        percentageIncrease: -89.29,
        totalBalance: 533.92,
        totalCoins: 2,
        coinsWithKnownBalance: 1,
        coinsWithKnownBalanceAndFiat: 1,
        savedAssets: const ['BTC'],
        missingAssets: const ['LCC'],
        selectedPeriod: const Duration(days: 365),
      ),
    );
    when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: SizedBox(
            height: 340,
            child: BlocProvider<PortfolioGrowthBloc>.value(
              value: bloc,
              child: PortfolioGrowthChart(initialCoins: coins),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketChartHeaderControls>(
            find.byType(MarketChartHeaderControls),
          )
          .percentageIncrease,
      isNull,
    );
    expect(find.byType(LineChart), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'session chart renders changing coverage, flat and rising totals',
    (tester) async {
      final bloc = _Growth();
      when(() => bloc.state).thenReturn(const PortfolioGrowthInitial());
      when(() => bloc.stream).thenAnswer((_) => const Stream.empty());
      final now = DateTime.now().subtract(const Duration(minutes: 1));
      final s = SessionPortfolio();
      final coins = [setCoin(coinAbbr: 'LCC'), setCoin(coinAbbr: 'AVN')];
      s.record(now, {'LCC': 271.66, 'AVN': 5});
      await tester.pumpWidget(
        MaterialApp(
          theme: theme.global.dark,
          home: Scaffold(
            body: SizedBox(
              height: 340,
              child: BlocProvider<PortfolioGrowthBloc>.value(
                value: bloc,
                child: ListenableBuilder(
                  listenable: s,
                  builder: (_, __) => PortfolioGrowthChart(
                    initialCoins: coins,
                    observations: s,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('First reading'), findsOneWidget);
      s.record(
        now.add(SessionPortfolio.interval),
        {'LCC': 271.66},
        reasons: {'AVN': 'USD price unavailable'},
      );
      await tester.pumpAndSettle();
      expect(find.byType(LineChart), findsOneWidget);
      expect(tester.takeException(), isNull);
      final flatLine = tester.widget<LineChart>(find.byType(LineChart));
      final scale = flatLine.elements.whereType<ChartAxisLabels>().firstWhere(
        (a) => a.isVertical,
      );
      expect(scale.count, 4);
      expect(
        scale.labelBuilder(
          (flatLine.rangeExtent.min! + flatLine.rangeExtent.max!) / 2,
        ),
        r'$271.66',
      );
      await tester.tap(find.textContaining('Partial'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('AVN - USD price unavailable'),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      s.record(now.add(SessionPortfolio.interval * 2), {'LCC': 275, 'AVN': 5});
      await tester.pumpAndSettle();
      expect(find.byType(LineChart), findsOneWidget);
      expect(tester.takeException(), isNull);
      s.clear();
      await tester.pumpAndSettle();
      expect(find.byType(LineChart), findsNothing);
    },
  );
}
