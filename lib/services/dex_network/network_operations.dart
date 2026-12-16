import 'token_swap_guard.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';

class MarketBotActive extends StateError {
  MarketBotActive() : super('Stop the bot before switching networks.');
}

class SecondaryMarketUnavailable implements Exception {
  const SecondaryMarketUnavailable();
}

enum DexNetwork {
  komodo(8762),
  gleec(6133);

  const DexNetwork(this.netId);
  final int netId;
}

/// One transport generation and one signing engine at a time.
/// Changing the transport never forwards a previously queued request.
class NetworkOperations implements IKdfOperations {
  NetworkOperations(this.backends, {this.afterStart});
  final Future<void> Function(DexNetwork)? afterStart;
  final Map<DexNetwork, IKdfOperations> backends;
  DexNetwork network = DexNetwork.komodo;
  int generation = 0;
  bool _changing = false, _starting = false, _disposed = false;
  int _mutations = 0;
  IKdfOperations get _active => backends[network]!;
  void _guard() {
    if (_changing || _disposed)
      throw StateError('Network transition in progress');
  }

  Future<void> select(
    DexNetwork target, {
    required Future<bool> Function() signedIn,
  }) async {
    _guard();
    if (target == network) return;
    if (_starting || _mutations != 0)
      throw StateError('Network operation in progress');
    _changing = true;
    try {
      if (await signedIn())
        throw StateError('Log out before changing the trading network');
      generation++;
      final stopped = await _active.kdfStop();
      if (stopped != StopStatus.ok && stopped != StopStatus.notRunning) {
        throw StateError('Previous network shutdown unconfirmed');
      }
      if (await _active.isRunning())
        throw StateError('Previous network is still running');
      _tokenSwapGuard.configure(null);
      network = target;
    } finally {
      _changing = false;
    }
  }

  final _tokenSwapGuard = TokenSwapGuard();

  @override
  Future<Map<String, dynamic>> mm2Rpc(Map<String, dynamic> request) async {
    _guard();
    _tokenSwapGuard.check(request);
    if (network == DexNetwork.gleec &&
        request['method'] == 'start_simple_market_maker_bot') {
      throw StateError(
        'Trading bot settings are not yet scoped to network 6133',
      );
    }
    if (network == DexNetwork.gleec &&
        const {
          'delete_wallet',
          'change_mnemonic_password',
        }.contains(request['method'])) {
      throw StateError(
        'Copied wallet management is unavailable on network 6133',
      );
    }
    final epoch = generation, backend = _active;
    // Conservative: only named read methods can overlap a network transition.
    final read = const {
      'version',
      'orderbook',
      'best_orders',
      'get_directly_connected_peers',
      'my_balance',
      'get_enabled_coins',
      'my_orders',
      'my_recent_swaps',
      'active_swaps',
      'trade_preimage',
      'max_taker_vol',
      'max_maker_vol',
      'min_trading_vol',
    }.contains(request['method']);
    if (!read) _mutations++;
    try {
      final response = await backend.mm2Rpc(Map<String, dynamic>.of(request));
      if (_disposed || epoch != generation || !identical(backend, _active)) {
        throw StateError('Response belongs to a previous network');
      }
      return response;
    } finally {
      if (!read) _mutations--;
    }
  }

  @override
  Future<KdfStartupResult> kdfMain(
    Map<String, dynamic> params, {
    int? logLevel,
  }) async {
    _guard();
    if (_starting) throw StateError('Network startup in progress');
    _starting = true;
    try {
      final result = await _active.kdfMain(params, logLevel: logLevel);
      if (result == KdfStartupResult.ok) {
        _tokenSwapGuard.configure(params['coins']);
        await afterStart?.call(network);
      }
      return result;
    } finally {
      _starting = false;
    }
  }

  @override
  Future<StopStatus> kdfStop() => _active.kdfStop();
  @override
  Future<MainStatus> kdfMainStatus() {
    _guard();
    return _active.kdfMainStatus();
  }

  @override
  Future<bool> isRunning() => _active.isRunning();
  @override
  Future<String?> version() {
    _guard();
    return _active.version();
  }

  @override
  Future<void> validateSetup() => _active.validateSetup();
  @override
  Future<bool> isAvailable(IKdfHostConfig config) =>
      _active.isAvailable(config);
  @override
  String get operationsName => 'network-scoped-${network.netId}';
  @override
  void resetHttpClient() => _active.resetHttpClient();
  @override
  void dispose() {
    _disposed = true;
    generation++;
    for (final backend in backends.values) {
      backend.dispose();
    }
  }
}
