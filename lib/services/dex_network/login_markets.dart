import 'dart:async';

import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'market_quotes.dart';
import 'network_operations.dart';

/// KDF subscribes a pair to the P2P network on the first orderbook read.
/// Let each engine prepare its own markets without changing the displayed
/// network, publishing private results to the UI or re-submitting an order.
Future<void> prepareLoginMarkets({
  required IKdfOperations engine,
  required DexNetwork network,
  required String password,
  required bool Function() current,
  void Function(String)? diagnostic,
}) async {
  final pairs = <(String, String)>{};
  void addPair(Object? a, Object? b) {
    if (a is! String || b is! String || a.isEmpty || b.isEmpty || a == b) {
      return;
    }
    if (!pairs.contains((b, a))) pairs.add((a, b));
  }

  addPair('LCC', 'LTC');
  if (!current()) return;
  try {
    final reply = await engine
        .mm2Rpc({'method': 'my_orders', 'userpass': password})
        .timeout(const Duration(seconds: 5));
    if (!current()) return;
    final result = reply['result'];
    if (reply['error'] == null && result is Map) {
      for (final section in ['maker_orders', 'taker_orders']) {
        final rows = result[section];
        if (rows is! Map) continue;
        for (final row in rows.values.whereType<Map>()) {
          final pair = section == 'maker_orders' ? row : row['request'];
          if (pair is Map) addPair(pair['base'], pair['rel']);
        }
      }
    }
  } catch (_) {
    if (!current()) return;
    diagnostic?.call('market login netid=${network.netId} orders=unavailable');
  }

  // One read at a time per engine, even with many orders on the same pair.
  var ready = 0;
  for (final pair in pairs) {
    if (!current()) return;
    try {
      final reply = await readMarketQuotes(
        engine: engine,
        network: network,
        request: {
          'method': 'orderbook',
          'mmrpc': '2.0',
          'userpass': password,
          'params': {'base': pair.$1, 'rel': pair.$2},
        },
        current: current,
        diagnostic: diagnostic,
      );
      if (reply['result'] is Map && reply['error'] == null) ready++;
    } catch (_) {
      if (!current()) return;
      // A failure on one pair must not prevent the rest from subscribing.
    }
  }
  if (current()) {
    diagnostic?.call(
      'market login netid=${network.netId} books=$ready/${pairs.length}',
    );
  }
}
