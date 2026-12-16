import 'dart:math';
import 'package:flutter/foundation.dart';

/// Observations live only as long as the authenticated wallet screen.
class SessionPortfolio extends ChangeNotifier {
  static const interval = Duration(seconds: 10);
  Map<String, String> _reasons = const {};
  String reason(String coin) =>
      _reasons[coin] ?? 'waiting for a comparable reading';

  // Address formats share a market quote, never balances.
  static double? quote(
    String symbol,
    double? direct,
    double? Function(String) lookup,
  ) {
    if (direct != null && direct.isFinite && direct > 0) return direct;
    if (symbol == 'LCC') return lookup('LCC-SEGWIT');
    if (symbol == 'LCC-segwit') return lookup('LCC');
    return null;
  }

  final _samples = <({DateTime at, Map<String, double> values})>[];

  static double? usd(double? balance, double? price) {
    if (balance == null || !balance.isFinite || balance < 0) return null;
    if (balance == 0) return 0;
    if (price == null || !price.isFinite || price <= 0) return null;
    final value = balance * price;
    return value.isFinite ? value : null;
  }

  void clear() {
    _samples.clear();
    _reasons = const {};
    notifyListeners();
  }

  void record(
    DateTime at,
    Map<String, double> values, {
    Map<String, String> reasons = const {},
  }) {
    if (_samples.isNotEmpty) {
      final gap = at.difference(_samples.last.at);
      if (gap.isNegative || gap > const Duration(minutes: 2)) {
        _samples.clear();
      } else if (gap < interval - const Duration(seconds: 1)) {
        // Allow sub-second jitter in the periodic timer.
        return;
      }
    }
    _reasons = Map.unmodifiable(reasons);
    _samples.removeWhere((s) => at.difference(s.at) > const Duration(days: 1));
    _samples.add((at: at, values: Map.unmodifiable(values)));
    notifyListeners();
  }

  ({List<Point<double>> points, List<String> missing, bool daily}) series(
    Iterable<String> assets,
    DateTime now,
    Duration period, {
    Map<String, Point<double>> dailyValues = const {},
  }) {
    final requested = assets.toSet();
    final points = <Point<double>>[];
    final latest = _samples.lastOrNull?.values ?? const <String, double>{};
    final covered = requested.where(latest.containsKey).toSet();
    if (_samples.length >= 2) {
      final previous = _samples[_samples.length - 2];
      if (now.difference(previous.at) <= period &&
          covered.any(previous.values.containsKey)) {
        covered.removeWhere((key) => !previous.values.containsKey(key));
      }
    }
    final utc = now.toUtc();
    final midnight = DateTime.utc(utc.year, utc.month, utc.day);
    final epoch = midnight.millisecondsSinceEpoch.toDouble();
    final matching = covered.where((key) {
      final value = dailyValues[key];
      return value != null &&
          value.x == epoch &&
          value.y.isFinite &&
          value.y >= 0;
    }).toSet();
    final daily =
        period == const Duration(days: 1) &&
        matching.isNotEmpty &&
        _samples.first.at.isAfter(midnight) &&
        !_samples.last.at.isAfter(now) &&
        now.difference(_samples.last.at) <= const Duration(minutes: 2);
    if (daily) covered.retainAll(matching);
    if (covered.isNotEmpty) {
      for (final sample in _samples.reversed) {
        if (sample.at.isAfter(now) || now.difference(sample.at) > period) break;
        // Recompute older totals for exactly the same basket.
        if (!covered.every(sample.values.containsKey)) break;
        final total = covered.fold<double>(
          0,
          (sum, key) => sum + sample.values[key]!,
        );
        if (!total.isFinite) break;
        points.add(Point(sample.at.millisecondsSinceEpoch.toDouble(), total));
      }
    }
    if (daily && points.isNotEmpty) {
      final total = covered.fold<double>(
        0,
        (sum, key) => sum + dailyValues[key]!.y,
      );
      if (total.isFinite) points.add(Point(epoch, total));
    }
    return (
      daily: daily && points.isNotEmpty && points.last.x == epoch,
      points: points.reversed.toList(),
      missing: requested.difference(covered).toList(),
    );
  }
}
