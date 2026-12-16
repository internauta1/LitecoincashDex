import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';

void main() {
  final end = DateTime.utc(2026, 12, 14);
  Point<double> point(int days, double y) => Point(
    end.subtract(Duration(days: days)).millisecondsSinceEpoch.toDouble(),
    y,
  );
  const week = Duration(days: 7);
  test(
    'the seven day header uses only visible samples, including both boundaries',
    () {
      final history = [
        point(12, 6818.68),
        point(7, 3500),
        point(1, 525.72),
        point(0, 526.78),
        point(-1, 500),
      ];
      final window = ChartPeriod(history, week, end: end);
      expect(window.lastValue, 526.78);
      expect(window.points.length, 3);
      expect(window.percentage, closeTo(-84.949142857, 0.00001));
      expect(
        ChartPeriod(history, const Duration(days: 1), end: end).percentage,
        closeTo(0.20163, 0.0001),
      );
    },
  );
  test(
    'no invented value or percentage for stale, single or zero-base observations',
    () {
      expect(ChartPeriod([point(8, 10)], week, end: end).lastValue, isNull);
      expect(ChartPeriod([point(1, 10)], week, end: end).percentage, isNull);
      expect(
        ChartPeriod([point(1, 0), point(0, 5)], week, end: end).percentage,
        isNull,
      );
      expect(
        ChartPeriod([point(1, 10), point(0, 10)], week, end: end).percentage,
        0,
      );
    },
  );
  test(
    'realized P&L carries prior amounts without using future transactions',
    () {
      final series = mergeRunningTotals([
        [point(10, 12), point(4, 17)],
        [point(9, 4), point(2, 2)],
      ]);
      expect(series.map((p) => p.y), [12, 16, 21, 19]);
      final window = ChartPeriod(series, week, end: end, realized: true);
      expect(window.change, 3);
      expect(window.percentage, 18.75);
      expect(window.points.first.x, window.startMs);
      expect(window.points.last.x, window.endMs);
    },
  );

  test(
    'zero opening uses first funded reading, keeping the visible zero history',
    () {
      final window = ChartPeriod(
        [point(6, 0), point(3, 150), point(0, 146.40)],
        week,
        end: end,
      );
      expect(window.fundedChange, closeTo(-2.4, 1e-8));
      expect(window.growthBase, point(3, 150));
      expect(window.points.first.y, 0);
      expect(
        ChartPeriod(
          [point(6, 0), point(0, 146.4)],
          week,
          end: end,
        ).fundedChange,
        isNull,
      );
    },
  );
  test('realized change uses only costs within the same period', () {
    final window = ChartPeriod(
      [point(9, -4.16), point(2, -4.80)],
      week,
      end: end,
      realized: true,
    );
    expect(
      window.realizedReturn([point(9, 99), point(2, 32), point(-1, 15)]),
      closeTo(-2, 1e-8),
    );
    expect(window.realizedReturn([]), isNull);
    expect(window.realizedReturn([point(2, 0)]), isNull);
  });

  test('neutral display requires a flat ledger with no disposals', () {
    final flat = ChartPeriod([point(8, 118.7)], week, end: end, realized: true);
    expect(flat.hasNoRealizedActivity([point(8, 32)]), isTrue);
    expect(flat.realizedReturn([]), isNull);
    expect(flat.hasNoRealizedActivity([point(1, 0)]), isFalse);
    expect(flat.hasNoRealizedActivity([point(1, double.nan)]), isFalse);
    expect(
      ChartPeriod([], week, end: end, realized: true).hasNoRealizedActivity([]),
      isFalse,
    );
    expect(
      ChartPeriod(
        [point(8, 10), point(3, 12), point(1, 10)],
        week,
        end: end,
        realized: true,
      ).hasNoRealizedActivity([]),
      isFalse,
    );
  });
}
