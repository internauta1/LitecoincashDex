import 'dart:math';

/// Uses observations inside the selected window only. Realized P&L is a
/// running ledger, so the last prior entry sets its opening value. Prices
/// are observations and must not be extended to the present.
class ChartPeriod {
  ChartPeriod(
    Iterable<Point<double>> history,
    Duration period, {
    required DateTime end,
    bool realized = false,
  }) : startMs = end.subtract(period).millisecondsSinceEpoch.toDouble(),
       endMs = end.millisecondsSinceEpoch.toDouble() {
    final ordered = history.where((p) => p.x.isFinite && p.x <= endMs).toList()
      ..sort((a, b) => a.x.compareTo(b.x));
    Point<double>? prior;
    for (final point in ordered) {
      if (point.x < startMs) {
        prior = point;
      } else {
        points.add(point);
      }
    }
    if (realized &&
        prior != null &&
        (points.isEmpty || points.first.x > startMs)) {
      points.insert(0, Point(startMs, prior.y));
    }
    if (realized && points.isNotEmpty && points.last.x < endMs) {
      points.add(Point(endMs, points.last.y));
    }
  }

  final double startMs;
  final double endMs;
  final points = <Point<double>>[];

  double? get lastValue =>
      points.isEmpty || !points.last.y.isFinite ? null : points.last.y;

  double? get change {
    if (points.length < 2 || points.first.x == points.last.x) return null;
    final delta = points.last.y - points.first.y;
    return delta.isFinite ? delta : null;
  }

  // A zero opening balance has no relative change. Compare only the
  // funded interval and let the UI identify its starting observation.
  Point<double>? get growthBase {
    if (points.length < 2) return null;
    final base = points.where((p) => p.y.isFinite && p.y > 0).firstOrNull;
    return base != null && base.x < points.last.x ? base : null;
  }

  double? get fundedChange {
    final base = growthBase;
    final last = lastValue;
    if (base == null || last == null) return null;
    final ratio = 100 * (last - base.y) / base.y;
    return ratio.isFinite ? ratio : null;
  }

  // A neutral activity indicator is distinct from a computed FIFO return.
  bool hasNoRealizedActivity(Iterable<Point<double>> costs) =>
      change == 0 &&
      points.every((point) => point.y == points.first.y) &&
      !costs.any((cost) => cost.x > startMs && cost.x <= endMs);

  double? realizedBasis(Iterable<Point<double>> costs) {
    var basis = 0.0;
    for (final item in costs) {
      if (item.x <= startMs || item.x > endMs) continue;
      if (!item.y.isFinite || item.y <= 0) return null;
      basis += item.y;
    }
    if (!basis.isFinite || basis <= 0) return null;
    return basis;
  }

  double? realizedReturn(Iterable<Point<double>> costs) {
    final delta = change;
    final basis = realizedBasis(costs);
    if (delta == null || basis == null) return null;
    final ratio = 100 * delta / basis;
    return ratio.isFinite ? ratio : null;
  }

  double? get percentage {
    final delta = change;
    if (delta == null || points.first.y <= 0) return null;
    final ratio = 100 * delta / points.first.y;
    return ratio.isFinite ? ratio : null;
  }
}

/// Each series is cumulative. At each event use only the last known
/// value for each asset, never a later observation.
List<Point<double>> mergeRunningTotals(Iterable<List<Point<double>>> series) {
  final changes = <double, double>{};
  for (final values in series) {
    var previous = 0.0;
    for (final point in values) {
      changes[point.x] = (changes[point.x] ?? 0) + (point.y - previous);
      previous = point.y;
    }
  }
  var total = 0.0;
  final times = changes.keys.toList()..sort();
  return [
    for (final time in times) Point<double>(time, total += changes[time]!),
  ];
}
