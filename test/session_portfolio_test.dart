import 'dart:math' show Point;
import 'package:web_dex/bloc/cex_market_data/common/session_portfolio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';

void main() {
  final start = DateTime.utc(2026, 1, 1);
  const hour = Duration(hours: 1);
  final second = start.add(SessionPortfolio.interval);
  test('unknown is not zero', () {
    expect(SessionPortfolio.usd(null, 2), isNull);
    expect(SessionPortfolio.usd(1, 0), isNull);
    expect(SessionPortfolio.usd(1, double.nan), isNull);
    expect(SessionPortfolio.usd(0, null), 0);
    expect(SessionPortfolio.usd(2, 3), 6);
  });
  test('no artificial changes across coverage or session boundaries', () {
    final s = SessionPortfolio();
    const assets = ['LCC', 'BTC'];
    s.record(start, {'LCC': 10});
    final first = s.series(assets, start, hour);
    expect(first.missing, ['BTC']);
    expect(ChartPeriod(first.points, hour, end: start).percentage, isNull);
    s.record(second, {'LCC': 11, 'BTC': 20});
    expect(s.series(assets, second, hour).points.last.y, 11);
    expect(
      ChartPeriod(
        s.series(['LCC'], second, hour).points,
        hour,
        end: second,
      ).percentage,
      10,
    );
    s.record(second.add(SessionPortfolio.interval), {'LCC': 11});
    expect(
      s
          .series(assets, second.add(SessionPortfolio.interval), hour)
          .points
          .length,
      3,
    );
    s.clear();
    expect(s.series(assets, second, hour).points, isEmpty);
  });
  test('rolling windows, unchanged prices, sleep and clock rollback', () {
    final s = SessionPortfolio();
    for (var i = 0; i <= 390; i++) {
      s.record(start.add(SessionPortfolio.interval * i), {'LCC': 10});
    }
    final end = start.add(SessionPortfolio.interval * 390);
    final points = s.series(['LCC'], end, hour).points;
    expect(points.length, 361);
    expect(ChartPeriod(points, hour, end: end).percentage, 0);
    expect(s.series(['LCC'], end, const Duration(days: 1)).points.length, 391);
    s.record(end.add(hour), {'LCC': 9});
    expect(s.series(['LCC'], end.add(hour), hour).points.length, 1);
    s.record(start, {'LCC': 2});
    expect(s.series(['LCC'], start, hour).points.single.y, 2);
  });

  test('LCC shares only the price with SegWit, never unrelated tokens', () {
    double? lookup(String id) => id == 'LCC-SEGWIT' ? 0.002 : null;
    expect(SessionPortfolio.quote('LCC', null, lookup), 0.002);
    expect(SessionPortfolio.quote('LCC', 0.001, lookup), 0.001);
    expect(SessionPortfolio.quote('AVN', null, lookup), isNull);
    expect(
      SessionPortfolio.usd(null, SessionPortfolio.quote('LCC', null, lookup)),
      isNull,
    );
  });
  test('intermittent quotes keep a consistent basis and recover', () {
    final s = SessionPortfolio();
    const keys = ['LCC', 'AVN'];
    for (var i = 0; i < 8; i++) {
      final at = start.add(SessionPortfolio.interval * i);
      s.record(at, {
        'LCC': 100 + i.toDouble(),
        if (i.isOdd || i == 6) 'AVN': 50,
      });
      final result = s.series(keys, at, hour);
      if (i > 0) expect(result.points.length, greaterThanOrEqualTo(2));
      if (i == 5)
        expect(ChartPeriod(result.points, hour, end: at).percentage, 5);
      if (i == 7) expect(result.points.map((p) => p.y), [155, 156, 157]);
    }
  });

  test('timer jitter does not lose the second tick and day is bounded', () {
    final s = SessionPortfolio();
    final next = start.add(const Duration(milliseconds: 9985));
    s.record(start, {'LCC': 10});
    s.record(next, {'LCC': 12});
    expect(s.series(['LCC'], next, hour).points.length, 2);
    for (var i = 1; i <= 1441; i++) {
      s.record(next.add(Duration(minutes: i)), {'LCC': 12});
    }
    final day = s.series(
      ['LCC'],
      next.add(const Duration(minutes: 1441)),
      const Duration(days: 1),
    );
    expect(day.points.length, 1441);
  });

  test('daily baseline only compares matching assets on the same UTC day', () {
    final now = start.add(const Duration(hours: 12));
    final epoch = start.millisecondsSinceEpoch.toDouble();
    final s = SessionPortfolio()..record(now, {'BTC': 110, 'AVN': 40});
    final daily = {
      'BTC': Point<double>(epoch, 100),
      'AVN': Point<double>(epoch - 86400000, 30),
    };
    const day = Duration(days: 1);
    final result = s.series(['BTC', 'AVN'], now, day, dailyValues: daily);
    expect(result.daily, isTrue);
    expect(result.missing, ['AVN']);
    expect(result.points.map((p) => p.y), [100, 110]);
    expect(ChartPeriod(result.points, day, end: now).fundedChange, 10);
    final short = s.series(['BTC', 'AVN'], now, hour, dailyValues: daily);
    expect(short.daily, isFalse);
    expect(short.points.single.y, 150);
    expect(s.series(['AVN'], now, day, dailyValues: daily).daily, isFalse);
    expect(
      SessionPortfolio().series(['BTC'], now, day, dailyValues: daily).points,
      isEmpty,
    );
    expect(
      s
          .series(
            ['BTC'],
            now.add(const Duration(minutes: 3)),
            day,
            dailyValues: daily,
          )
          .daily,
      isFalse,
    );
  });
}
