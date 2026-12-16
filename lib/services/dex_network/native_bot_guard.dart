import 'dart:async';
import 'market_address.dart';

/// Protects the original KDF bot's pair-wide operations. There is no
/// pricing, order creation or cancellation algorithm in this layer.
class BotCheckFailed implements Exception {
  const BotCheckFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

typedef _Rpc = Future<Map<String, dynamic>> Function(Map<String, dynamic>);
typedef _Pair = (String, String);

class NativeBotGuard {
  NativeBotGuard({this.pollDelay = const Duration(seconds: 2)});
  final Duration pollDelay;
  final _manual = <_Pair, int>{};
  final _reserved = <_Pair>{};
  bool _checking = false;
  bool get active => _reserved.isNotEmpty;

  static const _unavailable = BotCheckFailed(
    'Could not verify open orders. Refresh Swap → Orders and try again.',
  );

  static _Pair _key(Object? a, Object? b) {
    if (a is! String || b is! String || a.trim().isEmpty || b.trim().isEmpty) {
      throw _unavailable;
    }
    String asset(String id) =>
        id.toUpperCase().replaceFirst(RegExp(r'-SEGWIT$'), '');
    final x = asset(a), y = asset(b);
    return x.compareTo(y) < 0 ? (x, y) : (y, x);
  }

  /// A manual submission can be in flight before it appears in my_orders.
  Future<Map<String, dynamic>> manual(
    Map<String, dynamic> request,
    _Rpc send,
  ) async {
    final key = _key(request['base'], request['rel']);
    if (_reserved.contains(key)) {
      throw const BotCheckFailed(
        'Stop the trading bot before placing a manual order for this pair.',
      );
    }
    _manual[key] = (_manual[key] ?? 0) + 1;
    try {
      return await send(request);
    } finally {
      final count = _manual[key]!;
      if (count == 1) {
        _manual.remove(key);
      } else {
        _manual[key] = count - 1;
      }
    }
  }

  static void _checkBook(Map<String, dynamic> response, Set<_Pair> pairs) {
    final result = response['result'];
    if (response['error'] != null || result is! Map) throw _unavailable;
    for (final section in ['maker_orders', 'taker_orders']) {
      final orders = result[section];
      if (orders is! Map) throw _unavailable;
      for (final entry in orders.values) {
        if (entry is! Map) throw _unavailable;
        final row = section == 'taker_orders' ? entry['request'] : entry;
        if (row is! Map) throw _unavailable;
        final pair = _key(row['base'], row['rel']);
        if (pairs.contains(pair)) {
          throw BotCheckFailed(
            'Open order on ${pair.$1}/${pair.$2}. Check Swap → Orders. The bot was not started.',
          );
        }
      }
    }
  }

  static double _percentage(Object? value) {
    final fraction = value is Map && value.length == 1
        ? double.tryParse('${value['percentage']}')
        : null;
    if (fraction == null ||
        !fraction.isFinite ||
        fraction < 0 ||
        fraction > 1) {
      throw const BotCheckFailed('Check the trade volume percentages.');
    }
    return fraction;
  }

  Future<Map<String, dynamic>> start(
    Map<String, dynamic> request,
    _Rpc send,
    bool Function() current,
  ) async {
    if (_checking || active)
      throw const BotCheckFailed('Stop the active bot first.');
    final params = request['params'];
    final cfg = params is Map ? params['cfg'] : null;
    if (cfg is! Map || params is! Map || request['mmrpc'] != '2.0')
      throw _unavailable;
    final enabled = <String, Map<String, dynamic>>{};
    final pairs = <_Pair>{};
    for (final value in cfg.values) {
      if (value is! Map || value['enable'] is! bool) throw _unavailable;
      // KDF also cancels disabled pairs at shutdown if sent in cfg.
      if (value['enable'] == false) continue;
      final a = value['base'], b = value['rel'];
      final key = _key(a, b);
      if (!supportsManualPair(a, b) || key.$1 == key.$2 || !pairs.add(key)) {
        throw const BotCheckFailed('Check for unsupported or duplicate pairs.');
      }
      final spread = double.tryParse('${value['spread']}');
      final max = _percentage(value['max_volume']);
      final min = _percentage(value['min_volume']);
      if (max <= 0 ||
          min > max ||
          value['max'] == true ||
          spread == null ||
          !spread.isFinite ||
          spread <= 0) {
        throw const BotCheckFailed('Check the trade amounts and margin.');
      }
      if (_manual.containsKey(key)) {
        throw const BotCheckFailed(
          'A manual order is being submitted for this pair. Check Swap → Orders.',
        );
      }
      // The KDF registry key is case-sensitive, including "-segwit".
      enabled['$a/$b'] = Map<String, dynamic>.from(value);
    }
    if (enabled.isEmpty)
      throw const BotCheckFailed('Enable at least one pair.');
    final rpc = {
      ...request,
      'params': {
        'cfg': enabled,
        if (params['bot_refresh_rate'] != null)
          'bot_refresh_rate': params['bot_refresh_rate'],
      },
    };
    _reserved.addAll(pairs);
    _checking = true;
    bool submitted = false;
    try {
      if (!current()) throw _unavailable;
      final orders = await send({
        'method': 'my_orders',
        'userpass': request['userpass'],
      }).timeout(const Duration(seconds: 8));
      _checkBook(orders, pairs);
      if (!current()) throw _unavailable;
      submitted = true;
      final reply = await send(rpc);
      if (!current()) throw _unavailable;
      if (reply['error'] != null ||
          reply['error_type'] != null ||
          !_success(reply)) {
        if (reply['error_type'] == 'InvalidRequest' ||
            reply['error_type'] == 'InvalidParams')
          submitted = false;
        throw const BotCheckFailed(
          'Start not confirmed. Check the market and use Stop before retrying.',
        );
      }
      return reply;
    } finally {
      if (!submitted) _reserved.clear();
      _checking = false;
    }
  }

  static bool _success(Map reply) =>
      reply['result'] is Map && reply['result']['result'] == 'Success';

  /// Stop initially acknowledges Stopping. Retain the reservation until
  /// KDF confirms that its asynchronous order cleanup has completed.
  Future<Map<String, dynamic>> stop(
    Map<String, dynamic> request,
    _Rpc send,
    bool Function() current,
  ) async {
    if (_checking) throw const BotCheckFailed('A bot action is in progress.');
    final ok = {
      'mmrpc': '2.0',
      'id': request['id'],
      'result': {'result': 'Success'},
    };
    if (!active) return ok;
    _checking = true;
    final timer = Stopwatch()..start();
    try {
      while (current() && timer.elapsed < const Duration(seconds: 90)) {
        final reply = await send(request);
        if (!current()) break;
        final type = reply['error_type'];
        if (type == 'AlreadyStopped' || type == 'BotAlreadyStopped') {
          _reserved.clear();
          return ok;
        }
        if (type != 'AlreadyStopping' && !_success(reply)) break;
        await Future<void>.delayed(pollDelay);
      }
      throw const BotCheckFailed(
        'Stop not confirmed. Check the connection and try Stop again.',
      );
    } finally {
      _checking = false;
    }
  }
}
