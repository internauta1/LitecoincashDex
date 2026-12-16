import 'dart:async';
import 'token_swap_guard.dart';
import 'market_quotes.dart';
import 'login_markets.dart';
import 'native_bot_guard.dart';
import 'update_guard.dart';
import 'package:web_dex/bloc/app_shutdown.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'network_operations.dart';
import 'market_address.dart';

/// The account and its SSE stream belong to the primary SDK. Only DEX reads
/// follow the market selector. This transport is for the isolated trial.
class ParallelMarketOperations implements IKdfOperations {
  ParallelMarketOperations(
    this.primary,
    this.secondary,
    this.secondaryConfig, {
    required this.removeStartupFile,
    this.onStartupDuration,
    this.onMarketDiagnostic,
    this.platformParams,
    this.reviewedManualOrder,
    this.testMarket = false,
    this.nativeBot = false,
  });
  final bool Function(Object? method, DexNetwork network)? reviewedManualOrder;
  final bool testMarket;
  final bool nativeBot;
  NativeBotGuard _nativeGuard = NativeBotGuard();
  bool get botReserved => _nativeGuard.active;

  Future<void> checkUpdateSafety(String primaryPassword) async {
    final epoch = _sessionGeneration;
    if (_disposed || !_secondaryReady) throw checkBlocked;
    if (botReserved || _testBotActive) throw busyBot;
    Future<Map<String, dynamic>> active(IKdfOperations engine, String password) =>
        engine.mm2Rpc({
          'method': 'active_swaps',
          'mmrpc': '2.0',
          'userpass': password,
          'params': {'include_status': false},
        });
    await verifyIdleMarkets(
      () => active(primary, primaryPassword),
      () => active(secondary, secondaryConfig.rpcPassword),
    );
    if (_disposed || !_secondaryReady || epoch != _sessionGeneration) throw checkBlocked;
    if (botReserved || _testBotActive) throw busyBot;
  }
  final void Function(String)? onMarketDiagnostic;
  bool _testBotActive = false;
  bool _testCoinsVerified = false;
  static const _start = 'start_simple_market_maker_bot';
  static const _stop = 'stop_simple_market_maker_bot';

  static bool _testPair(Map pair) =>
      isTestMarketPair(pair['base'], pair['rel']);

  bool _testRequest(Map request) {
    final method = request['method'];
    if (method == _stop || method == 'cancel_order') return true;
    if (!_testCoinsVerified) return false;
    final params = request['params'];
    if (method == _start) {
      final cfg = params is Map ? params['cfg'] : null;
      return cfg is Map &&
          cfg.isNotEmpty &&
          cfg.values.every((v) => v is Map && _testPair(v)) &&
          cfg.values.any((v) => v is Map && v['enable'] == true);
    }
    return (method == 'sell' || method == 'setprice') &&
        _testPair(request) &&
        params == null;
  }

  final IKdfOperations primary, secondary;
  final LocalConfig secondaryConfig;
  final Future<void> Function() removeStartupFile;
  final void Function(DexNetwork, Duration)? onStartupDuration;
  DexNetwork market = DexNetwork.komodo;
  bool _secondaryReady = false, _disposed = false;
  bool _hdLogin = false;
  final Future<Map<String, dynamic>> Function(String ticker)? platformParams;
  final _nativePlatforms = <String>{};
  final _tokenPlatforms = <String, String>{};
  final _pendingTokenChecks = <String, Future<String?>>{};
  int _view = 0, _sessionGeneration = 0;
  Future<void> _lifecycle = Future.value();
  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _lifecycle.then((_) => action());
    _lifecycle = next.then<void>((_) {}, onError: (_, __) {});
    return next;
  }

  Future<void> select(DexNetwork target) async {
    if (_disposed) throw StateError('Network sessions closed');
    if ((_testBotActive || botReserved) && market != target) {
      throw MarketBotActive();
    }
    if (target == DexNetwork.gleec && !_secondaryReady) {
      throw const SecondaryMarketUnavailable();
    }
    market = target;
    _view++;
  }

  Map<String, dynamic> _activationFor(
    Map<String, dynamic> request,
    DexNetwork network,
  ) {
    final method = request['method'];
    final eth =
        method == 'enable_eth_with_tokens' ||
        method == 'task::enable_eth::init';
    if (!_hdLogin ||
        (!eth && method != 'electrum' && method != 'task::enable_utxo::init'))
      return Map.of(request);
    final legacy = method == 'electrum';
    final params = request['params'];
    if (!legacy && params is! Map<String, dynamic>) return Map.of(request);
    final ticker = legacy ? request['coin'] : params['ticker'];
    if (!supportsMarketAddresses(ticker)) return Map.of(request);
    final source = legacy
        ? request
        : eth
        ? params
        : params['activation_params'];
    if (source is! Map<String, dynamic>)
      throw StateError('Invalid UTXO activation parameters');
    final policy = source['priv_key_policy'];
    if (policy != null && policy != 'ContextPrivKey') return Map.of(request);
    final index = marketAddressIndex(network);
    final minimum = source['min_addresses_number'];
    if (minimum != null && (minimum is! int || minimum < 0))
      throw StateError('Invalid HD address count');
    final activation = {
      ...source,
      'path_to_address': {
        'account_id': 0,
        'chain': 'External',
        'address_id': index,
      },
      // The primary SDK supplies the wallet address catalogue for both markets.
      'min_addresses_number': minimum is int && minimum > 2 ? minimum : 2,
    };
    if (eth) return {...request, 'params': activation};
    return legacy
        ? activation
        : {
            ...request,
            'params': {...params, 'activation_params': activation},
          };
  }

  static const marketReads = {
    'orderbook',
    'best_orders',
    'my_orders',
    'my_recent_swaps',
    'my_swap_status',
    'active_swaps',
    'trade_preimage',
    'max_taker_vol',
    'max_maker_vol',
    'min_trading_vol',
    'order_status',
  };
  static const trades = {
    'buy',
    'sell',
    'setprice',
    'update_maker_order',
    'cancel_order',
    'cancel_all_orders',
    'cancel_swap',
    'start_swap',
    'recover_funds_of_swap',
    'start_simple_market_maker_bot',
  };

  /// Resolve the destination independently of whether execution is permitted.
  /// Otherwise relaxing a validation guard can silently send an order to 8762.
  DexNetwork destinationFor(Object? method) =>
      marketReads.contains(method) ||
          trades.contains(method) ||
          ((testMarket || nativeBot) && method == _stop)
      ? market
      : DexNetwork.komodo;

  // Recover a missing catalogue token only during a quote. Order writes are
  // never retried. The second engine inherits its own activated HD platform.
  Future<String?> _prepareMissingToken(
    String token,
    String platform,
    int epoch,
  ) async {
    bool current() =>
        !_disposed && _secondaryReady && epoch == _sessionGeneration;
    Future<Set<String>> enabled(IKdfOperations engine, String password) async {
      final response = await engine.mm2Rpc({
        'mmrpc': '2.0',
        'method': 'get_enabled_coins',
        'userpass': password,
      });
      final result = response['result'];
      if (result is! Map || result['coins'] is! List) {
        throw StateError('Enabled assets unavailable');
      }
      return {
        for (final row in (result['coins'] as List).whereType<Map>())
          if (row['ticker'] is String) row['ticker'] as String,
      };
    }

    try {
      final password = secondaryConfig.rpcPassword;
      var coins = await enabled(secondary, password);
      if (!current()) return 'Market session changed.';
      if (!coins.contains(platform)) {
        final load = platformParams;
        if (load == null)
          return 'Activate $platform on GLEEC 6133 before quoting $token.';
        final params = await load(platform);
        if (!current()) return 'Market session changed.';
        final activation = await secondary.mm2Rpc(
          _activationFor({
            'mmrpc': '2.0',
            'method': 'enable_eth_with_tokens',
            'userpass': password,
            'params': {
              ...params,
              'ticker': platform,
              'erc20_tokens_requests': <dynamic>[],
              'get_balances': true,
            },
          }, DexNetwork.gleec),
        );
        if (!current()) return 'Market session changed.';
        coins = await enabled(secondary, password);
        if (!current()) return 'Market session changed.';
        if (!coins.contains(platform)) {
          final category = activation['error_type'];
          const known = {
            'PlatformCoinCreationError',
            'PlatformConfigIsNotFound',
            'CoinProtocolParseError',
            'UnexpectedDerivationMethod',
            'UnexpectedPlatformProtocol',
            'PlatformIsAlreadyActivated',
            'Transport',
            'InternalError',
            'PrivKeyNotAllowed',
            'InvalidPayload',
            'UnreachableNodes',
          };
          final detail = known.contains(category) ? ' ($category)' : '';
          return 'GLEEC 6133 could not activate $platform$detail.';
        }
      }
      if (platform == token || coins.contains(token)) return null;
      final activation = await secondary.mm2Rpc({
        'mmrpc': '2.0',
        'method': 'enable_erc20',
        'userpass': password,
        'params': {'ticker': token, 'activation_params': <String, dynamic>{}},
      });
      if (!current()) return 'Market session changed.';
      if (activation.containsKey('error') || activation['result'] == null) {
        if (!(await enabled(secondary, password)).contains(token)) {
          return 'GLEEC 6133 could not activate $token on $platform.';
        }
      }
      return null;
    } catch (_) {
      return 'Could not verify $token activation on GLEEC 6133.';
    }
  }

  final _tokenSwapGuard = TokenSwapGuard();

  @override
  Future<Map<String, dynamic>> mm2Rpc(Map<String, dynamic> request) async {
    if (_disposed) throw StateError('Network sessions closed');
    _tokenSwapGuard.check(request);
    final method = request['method'];
    final native = nativeBot && !testMarket;
    final botCommand = (testMarket || native) && (method == _start || method == _stop);
    if (trades.contains(method) || botCommand) {
      if (testMarket && !_testRequest(request)) {
        throw StateError('Test wallet only supports DOC/MARTY.');
      }
      final permitted =
          _hdLogin &&
          (_secondaryReady ||
              (method == 'cancel_order' && market == DexNetwork.komodo)) &&
          reviewedManualOrder?.call(method, market) == true;
      final scopedPair = supportsManualPair(request['base'], request['rel']);
      if (!permitted ||
          !(botCommand ||
              method == 'cancel_order' ||
              ((method == 'sell' || method == 'setprice') && scopedPair))) {
        throw StateError(
          'A reviewed manual order on a supported HD pair is required',
        );
      }
    }
    if (method == 'stop') {
      final stopped = await kdfStop();
      if (stopped != StopStatus.ok && stopped != StopStatus.notRunning) {
        throw StateError('Shutdown unconfirmed');
      }
      return {'result': 'success'};
    }
    // Activation tasks have engine-local IDs. Only mirror their initiation.
    // Status/cancel/user_action from the wallet belongs to the primary task.
    if (const {
      'electrum',
      'enable_eth_with_tokens',
      'task::enable_utxo::init',
      'task::enable_eth::init',
      'enable_erc20',
      'disable_coin',
    }.contains(method)) {
      final epoch = _sessionGeneration;
      final result = await primary.mm2Rpc(
        _activationFor(request, DexNetwork.komodo),
      );
      if (_secondaryReady &&
          epoch == _sessionGeneration &&
          !result.containsKey('error')) {
        try {
          await secondary.mm2Rpc({
            ..._activationFor(request, DexNetwork.gleec),
            'userpass': secondaryConfig.rpcPassword,
          });
        } catch (_) {
          // Secondary preimage/volume queries surface its own activation state.
        }
      }
      return result;
    }
    final network = destinationFor(method);
    if (!botCommand &&
        !marketReads.contains(method) &&
        !trades.contains(method)) {
      return primary.mm2Rpc(request);
    }
    final view = _view;
    if (network == DexNetwork.gleec && !_secondaryReady) {
      throw StateError('Selected market unavailable');
    }
    final rpc = Map<String, dynamic>.of(request);
    if (network == DexNetwork.gleec)
      rpc['userpass'] = secondaryConfig.rpcPassword;
    final epoch = _sessionGeneration;
    if (method == 'orderbook' || method == 'best_orders') {
      return readMarketQuotes(
        engine: network == DexNetwork.komodo ? primary : secondary,
        network: network,
        request: rpc,
        diagnostic: onMarketDiagnostic,
        current: () =>
            !_disposed &&
            !appShutdown.isClosing &&
            view == _view &&
            epoch == _sessionGeneration &&
            network == market,
      );
    }
    final engine = network == DexNetwork.komodo ? primary : secondary;
    if (native && botCommand) {
      bool current() => !_disposed && !appShutdown.isClosing && _hdLogin &&
          _secondaryReady && epoch == _sessionGeneration && view == _view &&
          market == network && reviewedManualOrder?.call(method,network) == true;
      return method == _start
          ? _nativeGuard.start(rpc, engine.mm2Rpc, current)
          : _nativeGuard.stop(rpc, engine.mm2Rpc, current);
    }
    if (testMarket &&
        _testBotActive &&
        (method == 'sell' || method == 'setprice')) {
      throw StateError('Stop the bot before submitting manual orders.');
    }
    if (botCommand && method == _start) {
      if (_testBotActive) throw StateError('Stop the previous bot first.');
      _testBotActive = true;
    }
    var response = native && (method == 'sell' || method == 'setprice')
        ? await _nativeGuard.manual(rpc, engine.mm2Rpc)
        : await engine.mm2Rpc(rpc);
    if (_disposed || view != _view)
      throw StateError('Market selection changed');
    if (botCommand && epoch == _sessionGeneration) {
      final alreadyStopped = const {
        'AlreadyStopped',
        'BotAlreadyStopped',
      }.contains(response['error_type']);
      if (method == _stop &&
          ((response['result'] != null && response['error'] == null) ||
              alreadyStopped)) {
        _testBotActive = false;
      }
      if (method == _start &&
          response['error'] != null &&
          response['error_type'] != 'AlreadyStarted') {
        _testBotActive = false;
      }
    }
    final data = response['error_data'];
    final token = data is Map ? data['coin'] : null;
    final args = request['params'];
    if (_hdLogin &&
        network == DexNetwork.gleec &&
        method == 'trade_preimage' &&
        response['error_type'] == 'NoSuchCoin' &&
        token is String &&
        args is Map &&
        (args['base'] == token || args['rel'] == token) &&
        (_tokenPlatforms.containsKey(token) ||
            _nativePlatforms.contains(token)) &&
        epoch == _sessionGeneration) {
      final pending = _pendingTokenChecks.putIfAbsent(
        token,
        () =>
            _prepareMissingToken(token, _tokenPlatforms[token] ?? token, epoch),
      );
      final problem = await pending;
      if (identical(_pendingTokenChecks[token], pending))
        _pendingTokenChecks.remove(token);
      if (_disposed ||
          !_secondaryReady ||
          view != _view ||
          epoch != _sessionGeneration) {
        throw StateError('Market selection changed');
      }
      if (problem != null) return {...response, 'error': problem};
      response = await secondary.mm2Rpc(rpc);
      if (_disposed || view != _view || epoch != _sessionGeneration)
        throw StateError('Market selection changed');
    }
    return response;
  }

  // Registration completes on the primary. Only sign in to a persisted,
  // named wallet on the second engine, never register or restore it again.
  static Future<String> _activeHdIdentity(
    IKdfOperations engine,
    String name,
    String rpcPassword,
  ) async {
    Future<Map> read(String method) async {
      final reply = await engine
          .mm2Rpc({
            'mmrpc': '2.0',
            'method': method,
            'userpass': rpcPassword,
            'params': <String, dynamic>{},
          })
          .timeout(const Duration(seconds: 5));
      final result = reply['result'];
      if (reply['error'] != null || result is! Map) {
        throw StateError('Unable to verify active wallet');
      }
      return result;
    }

    final wallets = await read('get_wallet_names');
    final names = wallets['wallet_names'];
    if (wallets['activated_wallet'] != name ||
        names is! List ||
        !names.contains(name)) {
      throw StateError('Wallet registration is incomplete');
    }
    final hash = (await read('get_public_key_hash'))['public_key_hash'];
    if (hash is! String || hash.isEmpty)
      throw StateError('Missing wallet identity');
    return hash;
  }

  static Map<String, dynamic> _loginAfterRegistration(
    Map<String, dynamic> params,
  ) => {
    for (final key in const [
      'mm2',
      'allow_weak_password',
      'netid',
      'gui',
      'wallet_password',
      'wallet_name',
      'dbdir',
      'userhome',
      'rpcip',
      'rpc_local_only',
      'enable_hd',
      'hd_account_id',
      'coins',
      'seednodes',
      'disable_p2p',
      'i_am_seed',
      'is_bootstrap_node',
      'event_streaming_configuration',
    ])
      if (params.containsKey(key)) key: params[key],
    'allow_registrations': false,
  };

  @override
  Future<KdfStartupResult> kdfMain(
    Map<String, dynamic> params, {
    int? logLevel,
  }) => _serialize(() async {
    if (_disposed) throw StateError('Network sessions closed');
    final timer = Stopwatch()..start();
    final result = await primary.kdfMain(params, logLevel: logLevel);
    onStartupDuration?.call(DexNetwork.komodo, timer.elapsed);
    if (result != KdfStartupResult.ok &&
        result != KdfStartupResult.alreadyRunning)
      return result;
    if (result == KdfStartupResult.alreadyRunning) return result;
    _sessionGeneration++;
    _secondaryReady = false;
    if (testMarket) {
      final catalogue = params['coins'];
      _testCoinsVerified =
          catalogue is List &&
          ['DOC', 'MARTY'].every((name) {
            final entries = catalogue.whereType<Map>().where(
              (entry) => entry['coin'] == name,
            );
            return entries.length == 1 &&
                entries.single['is_testnet'] == true &&
                entries.single['protocol']?['type'] == 'UTXO' &&
                entries.single['wallet_only'] != true;
          });
    }
    _tokenSwapGuard.configure(params['coins']);
    configureMarketAddresses(params['coins']);
    _tokenPlatforms.clear();
    _nativePlatforms.clear();
    final catalogue = params['coins'];
    if (catalogue is List) {
      for (final coin in catalogue.whereType<Map>()) {
        final ticker = coin['coin'];
        final protocol = coin['protocol'];
        if (ticker is String &&
            protocol is Map &&
            protocol['type'] == 'ETH' &&
            coin['wallet_only'] != true &&
            supportsMarketAddresses(ticker)) {
          _nativePlatforms.add(ticker);
        }
        if (ticker is! String ||
            protocol is! Map ||
            protocol['type'] != 'ERC20')
          continue;
        final details = protocol['protocol_data'];
        if (details is Map &&
            details['platform'] is String &&
            supportsManualPair(ticker, details['platform'])) {
          _tokenPlatforms[ticker] = details['platform'] as String;
        }
      }
    }
    final registering = params['allow_registrations'] == true;
    final name = params['wallet_name'];
    final hd = params['enable_hd'] == true && name is String && name.isNotEmpty;
    _hdLogin =
        hd &&
        params['allow_registrations'] == false &&
        !params.containsKey('passphrase');
    if (!registering && params.containsKey('passphrase')) return result;
    final password = params['wallet_password'];
    final rpcPassword = params['rpc_password'];
    if (registering &&
        (!hd ||
            password is! String ||
            password.isEmpty ||
            rpcPassword is! String ||
            rpcPassword.isEmpty))
      return result;

    timer.reset();
    try {
      if (await secondary.isRunning()) {
        throw StateError('Previous secondary session still active');
      }
      final identity = registering
          ? await _activeHdIdentity(
              primary,
              name as String,
              rpcPassword as String,
            )
          : null;
      final second = await secondary.kdfMain({
        ...(registering ? _loginAfterRegistration(params) : params),
        ...secondaryConfig.getConnectionParams(),
      }, logLevel: logLevel);
      if (second != KdfStartupResult.ok)
        throw StateError('Secondary startup failed');
      await removeStartupFile();
      if (registering) {
        final active = await _activeHdIdentity(
          secondary,
          name as String,
          secondaryConfig.rpcPassword,
        );
        if (active != identity) throw StateError('Secondary wallet mismatch');
        _hdLogin = true;
      }
      _secondaryReady = true;
    } catch (_) {
      _secondaryReady = false;
      await secondary.kdfStop();
    } finally {
      onStartupDuration?.call(DexNetwork.gleec, timer.elapsed);
    }
    if (!testMarket && params['disable_p2p'] != true &&
        name is String && name.isNotEmpty && rpcPassword is String &&
        rpcPassword.isNotEmpty && (!registering || _hdLogin)) {
      final epoch = _sessionGeneration;
      bool current() => !_disposed && !appShutdown.isClosing && epoch == _sessionGeneration;
      unawaited(prepareLoginMarkets(
        engine: primary,
        network: DexNetwork.komodo,
        password: rpcPassword,
        current: current,
        diagnostic: onMarketDiagnostic,
      ));
      if (_secondaryReady) {
        unawaited(prepareLoginMarkets(
          engine: secondary,
          network: DexNetwork.gleec,
          password: secondaryConfig.rpcPassword,
          current: () => current() && _secondaryReady,
          diagnostic: onMarketDiagnostic,
        ));
      }
    }
    return result;
  });
  @override
  Future<StopStatus> kdfStop() => _serialize(() async {
    _secondaryReady = false;
    _hdLogin = false;
    _testBotActive = false;
    _nativeGuard = NativeBotGuard();
    _testCoinsVerified = false;
    _sessionGeneration++;
    _pendingTokenChecks.clear();
    _tokenPlatforms.clear();
    _nativePlatforms.clear();
    _view++;
    final results = await Future.wait([primary.kdfStop(), secondary.kdfStop()]);
    for (final status in results) {
      if (status != StopStatus.ok && status != StopStatus.notRunning)
        return status;
    }
    return results.contains(StopStatus.ok)
        ? StopStatus.ok
        : StopStatus.notRunning;
  });
  @override
  Future<bool> isRunning() => primary.isRunning();
  @override
  Future<String?> version() => primary.version();
  @override
  Future<MainStatus> kdfMainStatus() => primary.kdfMainStatus();
  @override
  Future<void> validateSetup() => primary.validateSetup();
  @override
  Future<bool> isAvailable(IKdfHostConfig config) =>
      primary.isAvailable(config);
  @override
  String get operationsName => 'parallel-validation';
  @override
  void resetHttpClient() {
    primary.resetHttpClient();
    secondary.resetHttpClient();
  }

  @override
  void dispose() {
    _disposed = true;
    _view++;
    primary.dispose();
    secondary.dispose();
  }
}
