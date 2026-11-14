import 'package:app_theme/app_theme.dart' as app_theme;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/models/price_chart_data.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/price_chart_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/price_chart/price_chart_state.dart';
import 'package:web_dex/views/wallet/wallet_page/charts/coin_prices_chart.dart';

class _Prices extends Mock implements PriceChartBloc {}

void main() {
  test('a series without points has no drawable data', () {
    final info = CoinPriceInfo(
      ticker: 'LCC',
      id: 'LCC',
      name: 'Litecoin Cash',
      selectedPeriodIncreasePercentage: 0,
    );
    final empty = PriceChartDataSeries(info: info, data: []);
    final populated = PriceChartDataSeries(
      info: info,
      data: [PriceChartSeriesPoint(usdValue: 1, unixTimestamp: 1000)],
    );
    expect(PriceChartState(data: [empty]).hasData, isFalse);
    expect(PriceChartState(data: [empty, populated]).hasData, isTrue);
  });
  testWidgets('empty monthly statistics show a message instead of date axes', (
    tester,
  ) async {
    final prices = _Prices();
    when(() => prices.state).thenReturn(
      const PriceChartState(
        status: PriceChartStatus.success,
        selectedPeriod: Duration(days: 30),
      ),
    );
    when(
      () => prices.stream,
    ).thenAnswer((_) => const Stream<PriceChartState>.empty());
    await tester.pumpWidget(
      MaterialApp(
        theme: app_theme.theme.currentGlobal,
        home: Scaffold(
          body: BlocProvider<PriceChartBloc>.value(
            value: prices,
            child: const PriceChartPage(),
          ),
        ),
      ),
    );
    expect(find.text('No price data for this period.'), findsOneWidget);
    expect(find.byKey(const Key('price_chart')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
