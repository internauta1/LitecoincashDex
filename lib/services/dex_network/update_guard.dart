import 'dart:async';
import '../windows_update/release.dart';

const checkBlocked = UpdateProblem(
  'Could not verify both markets. Reconnect both networks and try again.',
);
const busyBot = UpdateProblem(
  'Stop the trading bot before installing the update.',
);
const busySwap = UpdateProblem(
  'Wait for swaps on both networks to finish before installing.',
);
const busyMarket = UpdateProblem(
  'A market operation is in progress. Please try again.',
);

/// Never rely on the selected tab or a cached In Progress counter.
Future<void> verifyIdleMarkets(
  Future<Map<String, dynamic>> Function() komodo,
  Future<Map<String, dynamic>> Function() gleec,
) async {
  try {
    final replies = await Future.wait([
      Future.sync(komodo),
      Future.sync(gleec),
    ]).timeout(const Duration(seconds: 8));
    for (final reply in replies) {
      final result = reply['result'];
      if (reply['error'] != null || result is! Map || result['uuids'] is! List)
        throw checkBlocked;
      if ((result['uuids'] as List).isNotEmpty) throw busySwap;
    }
  } on UpdateProblem {
    rethrow;
  } catch (_) {
    throw checkBlocked;
  }
}
