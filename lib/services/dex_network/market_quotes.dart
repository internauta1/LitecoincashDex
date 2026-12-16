import 'dart:async';

import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'network_operations.dart';

class MarketPeersUnavailable implements Exception {
  const MarketPeersUnavailable(this.network, {this.disconnected = false});
  final DexNetwork network;
  final bool disconnected;

  @override
  String toString() {
    final name = network == DexNetwork.gleec ? 'GLEEC 6133' : 'Komodo 8762';
    return disconnected
        ? 'No peers connected on $name. Retrying automatically.'
        : 'No market response on $name. Retrying automatically.';
  }
}

/// Reads stay on one KDF for their whole lifetime. Never replay a trade.
Future<Map<String, dynamic>> readMarketQuotes({
  required IKdfOperations engine,
  required DexNetwork network,
  required Map<String, dynamic> request,
  required bool Function() current,
  void Function(String)? diagnostic,
}) async {
  final method = request['method'];
  if (method != 'orderbook' && method != 'best_orders') {
    throw ArgumentError('Expected a public quote request');
  }
  void checkSession() {
    if (!current()) throw StateError('Market selection changed');
  }

  final timer = Stopwatch()..start();
  const budget = Duration(seconds: 9);
  const delays = [
    Duration.zero,
    Duration(milliseconds: 750),
    Duration(seconds: 2),
  ];
  int? peerCount;
  int attempts = 0;
  void report(String outcome) => diagnostic?.call(
    'market read netid=${network.netId} method=$method attempts=$attempts '
    'peers=${peerCount ?? "unknown"} outcome=$outcome',
  );

  try {
    for (final delay in delays) {
      if (delay != Duration.zero) await Future<void>.delayed(delay);
      checkSession();
      if (timer.elapsed >= budget) break;
      attempts++;
      final response = await engine
          .mm2Rpc(Map.of(request))
          .timeout(budget - timer.elapsed);
      checkSession();
      final error = response['error'];
      final type = error is Map ? error['error_type'] : response['error_type'];
      final failed = type == 'P2PSubscribeError' || type == 'P2PError';
      final result = response['result'];
      // KDF may serve an empty local book after its initial sync window
      // expires, even when it has not received a single remote offer.
      final emptyBook =
          method == 'orderbook' &&
          error == null &&
          type == null &&
          result is Map &&
          result['bids'] is List &&
          result['asks'] is List &&
          (result['bids'] as List).isEmpty &&
          (result['asks'] as List).isEmpty;
      if (!failed && !emptyBook) {
        if (attempts > 1)
          report(error == null && type == null ? 'recovered' : 'error');
        return response;
      }
      if (emptyBook || delay == delays.last) {
        final peers = await engine
            .mm2Rpc({
              'method': 'get_directly_connected_peers',
              if (request['userpass'] != null) 'userpass': request['userpass'],
            })
            .timeout(budget - timer.elapsed);
        checkSession();
        final connected = peers['result'];
        peerCount = connected is Map ? connected.length : null;
        if (emptyBook && connected is Map && connected.isNotEmpty) {
          if (attempts > 1) report('recovered_empty');
          return response;
        }
      }
    }
  } on TimeoutException {
    // The underlying request may still be in progress. Do not retry it here.
    checkSession();
    report('timeout');
    throw MarketPeersUnavailable(network);
  }
  report('peer_failure');
  throw MarketPeersUnavailable(network, disconnected: peerCount == 0);
}
