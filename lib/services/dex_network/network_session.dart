import 'dart:async';

import 'package:web_dex/bloc/app_shutdown.dart';
import 'package:flutter/foundation.dart';
import 'network_operations.dart';
import 'update_guard.dart';
export 'network_operations.dart' show DexNetwork;

const originalBotEnabled =
    bool.fromEnvironment('LCC_NEXT_ORIGINAL_BOT') &&
    bool.fromEnvironment('LCC_NEXT_WINDOWS_8762') &&
    ((bool.fromEnvironment('LCC_NEXT_DUAL_MANUAL') &&
            bool.fromEnvironment('LCC_NEXT_PRIVATE_MANUAL_TEST') &&
            bool.fromEnvironment('LCC_NEXT_ISOLATED')) ||
        (bool.fromEnvironment('LCC_NEXT_DUAL_NETWORK') &&
            bool.fromEnvironment('LCC_NEXT_VERIFIED_TOKEN_PAYMENTS') &&
            !bool.fromEnvironment('LCC_NEXT_PRIVATE_MANUAL_TEST') &&
            !bool.fromEnvironment('LCC_NEXT_ISOLATED'))) &&
    !bool.fromEnvironment('LCC_NEXT_DOC_TRIAL') &&
    !bool.fromEnvironment('LCC_NEXT_WALLET_ONLY_TEST');

class DexNetworkSession extends ChangeNotifier {
  bool Function()? botReserved;
  bool get botActive => botReserved?.call() == true;
  String get marketName => network == DexNetwork.komodo ? 'Komodo 8762' : 'GLEEC 6133';

  static final _walletCheck = Object();
  Future<T> withBotSession<T>(bool Function() valid, Future<T> Function() action) =>
      submitReviewed(generation, () => runZoned(action, zoneValues: {_walletCheck: valid}));

  bool get botSessionValid {
    final valid = Zone.current[_walletCheck];
    return valid is bool Function() && valid();
  }
  static final instance = DexNetworkSession();
  DexNetwork network = DexNetwork.komodo;
  int generation = 0;
  bool switching = false;
  bool ready = true;
  bool parallel = false;
  Future<void> Function(DexNetwork)? transition;
  Future<void> Function()? warmup;
  static final _reviewKey = Object();
  bool reviewedHere(Object? method, DexNetwork destination) {
    final ticket = Zone.current[_reviewKey];
    if (Zone.current[_walletCheck] != null && !botSessionValid) return false;
    return ticket is (DexNetworkSession, int, DexNetwork, String) &&
        identical(ticket.$1, this) &&
        ticket.$2 == generation &&
        ticket.$3 == destination &&
        destination == network &&
        ticket.$4 == method &&
        _manualSubmissions > 0 &&
        canSubmit(ticket.$2);
  }

  int _manualSubmissions = 0;
  Future<void> Function()? verifyUpdateSafety;
  bool _installing = false;

  /// Reserve both markets before the final live check. Hold the reservation
  /// across shutdown so no UI or bot submission can slip through.
  Future<void> reserveUpdate() async {
    if (_installing || switching || !ready || _manualSubmissions != 0 ||
        appShutdown.isClosing) throw busyMarket;
    if (botActive) throw busyBot;
    final check = verifyUpdateSafety;
    if (!parallel || check == null) throw checkBlocked;
    final epoch = generation;
    _installing = true;
    try {
      await check();
      if (botActive) throw busyBot;
      if (epoch != generation || !ready || switching || appShutdown.isClosing ||
          !identical(check, verifyUpdateSafety)) throw checkBlocked;
    } catch (_) {
      _installing = false;
      rethrow;
    }
  }

  void releaseUpdate() => _installing = false;

  bool canSubmit(int reviewedGeneration) =>
      ready &&
      !_installing &&
      !switching &&
      !appShutdown.isClosing &&
      reviewedGeneration == generation;

  Future<T> submitReviewed<T>(
    int reviewedGeneration,
    Future<T> Function() submit, {
    String method = '',
  }) async {
    if (!canSubmit(reviewedGeneration))
      throw StateError('Market selection changed');
    _manualSubmissions++;
    try {
      return await runZoned(
        submit,
        zoneValues: {_reviewKey: (this, reviewedGeneration, network, method)},
      );
    } finally {
      _manualSubmissions--;
    }
  }

  Future<void> select(DexNetwork target) async {
    if (_installing) throw busyMarket;
    if (appShutdown.isClosing) throw StateError('Application is closing');
    if (_manualSubmissions != 0)
      throw StateError('Order submission in progress');
    if (switching) throw StateError('Network transition in progress');
    if (network == target && ready) return;
    final change = transition;
    if (change == null) throw StateError('Trading network is unavailable');
    final previousReady = ready;
    final previousNetwork = network;
    switching = true;
    ready = false;
    notifyListeners();
    try {
      await change(target);
      network = target;
      generation++;
      if (appShutdown.isClosing) throw StateError('Application is closing');
      await warmup?.call();
      ready = true;
    } catch (_) {
      if (parallel && previousNetwork == network) ready = previousReady;
      rethrow;
    } finally {
      switching = false;
      notifyListeners();
    }
  }
}
