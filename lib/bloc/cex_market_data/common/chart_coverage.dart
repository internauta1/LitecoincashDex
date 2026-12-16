import 'dart:math' show Point;
import 'package:decimal/decimal.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/transaction_history/transaction_history_repo.dart';

enum ChartIssue implements Exception {
  noSource('No price source currently available'),
  prices('Historical prices unavailable'),
  format('Invalid asset data'),
  range('Incomplete data series'),
  lots('Incomplete acquisition history'),
  inactive('Not active'),
  cache('Not cached'),
  server('History service returned a server error'),
  history('Transaction history unavailable'),
  timeout('History request timed out'),
  unsupported('History unsupported'),
  invalid('Invalid history response');

  const ChartIssue(this.label);
  final String label;
}

/// Serialize chart requests per SDK. The next reader sees the SDK's updated
/// daily cache and backoff instead of starting another simultaneous request.
class ChartPriceQueue {
  static final _queues = Expando<ChartPriceQueue>();
  static ChartPriceQueue forSdk(Object sdk) =>
      _queues[sdk] ??= ChartPriceQueue();
  Future<void> _tail = Future.value();

  Future<Map<DateTime, Decimal>> read(
    Future<Map<DateTime, Decimal>> Function() fetch,
  ) {
    final result = _tail.then((_) => loadChartPrices(fetch));
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }
}

Future<Map<DateTime, Decimal>> loadChartPrices(
  Future<Map<DateTime, Decimal>> Function() read,
) async {
  try {
    final values = await read();
    if (values.isEmpty || values.values.any((p) => p <= Decimal.zero)) {
      throw ChartIssue.prices;
    }
    return values;
  } on StateError catch (error) {
    // The SDK uses StateError both for missing sources and invalid lifecycle.
    if (!error.message.startsWith('No repository supports ') ||
        !error.message.endsWith(' for fiatPriceHistory')) {
      rethrow;
    }
    throw ChartIssue.noSource;
  } on AuthException {
    rethrow;
  } on WalletChangedDisconnectException {
    rethrow;
  } on Exception {
    throw ChartIssue.prices;
  }
}

// Only disclose fixed categories. Never print provider payloads or wallet IDs.
String chartFailureCategory(Object error) => switch (error) {
  WalletChangedDisconnectException() || AuthException() => 'session',
  StateError() => 'state',
  TypeError() => 'type',
  UnsupportedError() => 'unsupported',
  RangeError() => 'range',
  FormatException() => 'format',
  TransactionFetchException() => 'history',
  _ => 'other',
};

/// One request only. Keep the affected assets even when no series survives.
class ChartCoverage {
  final dailyValues = <String, Point<double>>{};
  void captureDaily(String ticker, Iterable<Point<double>> points) {
    final now = DateTime.now().toUtc();
    final midnight = DateTime.utc(
      now.year,
      now.month,
      now.day,
    ).millisecondsSinceEpoch;
    for (final point in points) {
      if (point.x == midnight && point.y.isFinite && point.y >= 0) {
        dailyValues[ticker] = point;
        return;
      }
    }
  }

  final _issues = <String, ChartIssue>{};
  TransactionFetchException? _failure;
  final _saved = <String>{};
  List<String> get saved => _saved.toList()..sort();
  void recordSaved(String ticker) => _saved.add(ticker);
  int _completed = 0;
  void complete() => _completed++;

  bool recordDataFailure(String asset, Object error) {
    final issue = switch (error) {
      FormatException() => ChartIssue.format,
      RangeError() => ChartIssue.range,
      _ => null,
    };
    if (issue == null) return false;
    mark(asset, issue);
    return true;
  }

  bool get hasResponses => _completed > 0;
  void mark(String asset, ChartIssue issue) => _issues[asset] = issue;

  void miss(String asset, [TransactionFetchException? error]) {
    mark(asset, switch (error?.providerFailure?.reason) {
      HistoryProviderFailure.unavailable
          when (error?.providerFailure?.statusCode ?? 0) >= 500 =>
        ChartIssue.server,
      HistoryProviderFailure.timeout => ChartIssue.timeout,
      HistoryProviderFailure.unsupported => ChartIssue.unsupported,
      HistoryProviderFailure.invalidResponse => ChartIssue.invalid,
      _ => ChartIssue.history,
    });
    _failure ??= error;
  }

  List<String> get missing => _issues.keys.toList()..sort();
  List<String> get details => [
    for (final issue in ChartIssue.values)
      if (_issues.containsValue(issue))
        '${issue.label}: ${missing.where((key) => _issues[key] == issue).join(", ")}',
  ];

  void check(bool hasPoints) {
    if (!hasPoints && _issues.isNotEmpty) {
      throw _failure ?? TransactionFetchException('Incomplete history');
    }
  }
}

bool allowSavedHistory(TransactionFetchException error) {
  final reason = error.providerFailure?.reason;
  return reason == HistoryProviderFailure.unavailable ||
      reason == HistoryProviderFailure.timeout;
}
