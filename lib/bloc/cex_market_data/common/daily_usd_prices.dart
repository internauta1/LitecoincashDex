import 'dart:convert';
import 'package:decimal/decimal.dart';
import 'package:http/http.dart' as http;
import 'chart_coverage.dart';

/// Public daily prices only. No account identifiers or transaction dates
/// are transmitted. Only configured, verified asset pairs may use this route.
class DailyUsdPrices {
  DailyUsdPrices({http.Client Function()? client})
    : _client = client ?? http.Client.new;
  static final shared = DailyUsdPrices();
  final http.Client Function() _client;
  final _cache = <String, ({DateTime at, Map<DateTime, Decimal> data})>{};
  final _pending = <String, Future<Map<DateTime, Decimal>>>{};
  static const _ids = {
    'BTC': 'btc-bitcoin',
    'BTC-segwit': 'btc-bitcoin',
    'DOGE': 'doge-dogecoin',
    'LTC': 'ltc-litecoin',
    'LTC-segwit': 'ltc-litecoin',
    'AVN': 'avn-avian',
    'LCC': 'lcc-litecoin-cash',
    'LCC-segwit': 'lcc-litecoin-cash',
  };

  Future<Map<DateTime, Decimal>> read({
    required String ticker,
    required String? paprikaId,
    required String currency,
    required Iterable<DateTime> dates,
    required Future<Map<DateTime, Decimal>> Function() primary,
  }) async {
    final wanted = dates.toSet();
    Map<DateTime, Decimal> original = {};
    final allowed =
        paprikaId != null &&
        _ids[ticker] == paprikaId &&
        const {'USD', 'USDT'}.contains(currency.toUpperCase());
    try {
      original = await primary();
      if (!allowed || wanted.every(original.containsKey)) return original;
    } on ChartIssue catch (issue) {
      if (!allowed ||
          (issue != ChartIssue.noSource && issue != ChartIssue.prices))
        rethrow;
    }
    final now = DateTime.now().toUtc();
    final cached = _cache[paprikaId];
    final valid =
        cached != null &&
        !now.isBefore(cached.at) &&
        now.difference(cached.at) < const Duration(minutes: 15);
    final Map<DateTime, Decimal> data;
    try {
      data = valid
          ? cached.data
          : await (_pending[paprikaId] ??= _fetch(paprikaId, now).whenComplete(
              () {
                _pending.remove(paprikaId);
              },
            ));
    } on ChartIssue {
      if (original.isNotEmpty) return original;
      rethrow;
    }
    final result = {
      ...original,
      for (final day in wanted)
        if (!original.containsKey(day) && data.containsKey(day))
          day: data[day]!,
    };
    if (result.isEmpty) throw ChartIssue.range;
    return result;
  }

  Future<Map<DateTime, Decimal>> _fetch(String id, DateTime now) async {
    final start = now
        .subtract(const Duration(days: 364))
        .toIso8601String()
        .split('T')
        .first;
    final uri = Uri.https('api.coinpaprika.com', '/v1/tickers/$id/historical', {
      'interval': '1d',
      'start': start,
      'quote': 'usd',
    });
    final client = _client();
    try {
      final response = await client
          .send(http.Request('GET', uri)..followRedirects = false)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) throw ChartIssue.prices;
      final rows = jsonDecode(response.body);
      if (rows is! List || rows.isEmpty || rows.length > 366)
        throw ChartIssue.invalid;
      final result = <DateTime, Decimal>{};
      for (final row in rows) {
        if (row is! Map || row['timestamp'] is! String || row['price'] is! num)
          throw ChartIssue.invalid;
        final day = DateTime.parse(row['timestamp'] as String);
        final price = Decimal.parse(row['price'].toString());
        if (!day.isUtc ||
            day != DateTime.utc(day.year, day.month, day.day) ||
            day.isAfter(now) ||
            result.containsKey(day) ||
            price <= Decimal.zero)
          throw ChartIssue.invalid;
        result[day] = price;
      }
      _cache[id] = (at: now, data: result);
      return result;
    } on ChartIssue {
      rethrow;
    } on Exception {
      throw ChartIssue.prices;
    } finally {
      client.close();
    }
  }
}
