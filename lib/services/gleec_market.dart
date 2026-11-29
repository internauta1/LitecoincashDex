import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:komodo_defi_framework/src/config/kdf_config.dart';
import 'package:komodo_defi_framework/src/native/windows_kdf_endpoint_stub.dart'
    if (dart.library.ffi) 'package:komodo_defi_framework/src/native/windows_kdf_endpoint.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_interface.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_local_executable.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_native.dart'
    show prepareWindows8762KdfTemp;
import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart' as rpc;
import 'package:path/path.dart' as p;
import 'package:web_dex/bloc/app_shutdown.dart';

enum GleecMarketEngine { gleec, reloadedPreview }

enum GleecMarketStage {
  connecting,
  ready,
  peers,
  orderbook,
  bestOrders,
  complete,
  failed,
  stopping,
  stopped,
}

/// Market-only peer with an ephemeral identity unrelated to the user's wallet.
class GleecMarket {
  GleecMarket({
    String? binaryDirectory,
    this.onDiagnostic,
    this.onSupervisorDiagnostic,
    this.engine = GleecMarketEngine.gleec,
    Future<Directory> Function()? secureDirectory,
  }) : _binaryDirectory =
           binaryDirectory ?? p.dirname(Platform.resolvedExecutable),
       _secureDirectory = secureDirectory ?? prepareWindows8762KdfTemp;

  static final instance = GleecMarket(
    onDiagnostic: (stage) => debugPrint('market6133 phase=${stage.name}'),
    onSupervisorDiagnostic: (category) =>
        debugPrint('market6133 supervisor=$category'),
  );
  static const port = 17994;
  static const binaryName = bool.fromEnvironment('LCC_NEXT_ISOLATED')
      ? 'kdf_lccnext_6133_isolated.exe'
      : 'kdf_lccnext_6133.exe';
  static const binaryHash =
      '7a1af90ae7f8a1463fbe84ad4c06eeca8c046424521f9f7be3dee9d4f5edaf35';
  static const _assets = 'packages/komodo_defi_framework/assets/config';
  // Explicit, pinned test choice; never an automatic fallback.
  final GleecMarketEngine engine;
  String get _executableName =>
      engine == GleecMarketEngine.gleec ? binaryName : 'kdf-reloaded-6133.exe';
  String get _executableHash => engine == GleecMarketEngine.gleec
      ? binaryHash
      : '38e022564fc9c56e4a7472a331149fa5e5b21da758ebbd2ac8c0fdcc9dcd272a';
  final void Function(GleecMarketStage)? onDiagnostic;
  final void Function(String)? onSupervisorDiagnostic;
  void _supervisorDiagnostic(String message) {
    // Only fixed supervisor metadata, never RPC bodies or process output.
    final match = RegExp(
      r'^kdf phase=(start|exit|version|stop|rpc) category=([a-z_]+)',
    ).firstMatch(message);
    if (match != null) onSupervisorDiagnostic?.call('${match[1]}:${match[2]}');
  }

  final String _binaryDirectory;
  final Future<Directory> Function() _secureDirectory;
  WindowsKdfSupervisor? _engine;
  Future<void>? _starting;
  Future<void>? _stopping;
  File? _settings;

  String _randomSecret([int byteCount = 32]) {
    final rng = Random.secure();
    return base64Url.encode(
      List<int>.generate(byteCount, (_) => rng.nextInt(256)),
    );
  }

  Future<void> connect() async {
    final stopping = _stopping;
    if (stopping != null) await stopping;
    if (appShutdown.isClosing) throw StateError('Application is closing');
    await (_starting ??= _start().whenComplete(() => _starting = null));
  }

  Future<void> _start() async {
    if (!Platform.isWindows) throw UnsupportedError('Windows required');
    final existing = _engine;
    if (existing != null && await existing.version() != null) return;
    if (existing != null) await _release();
    onDiagnostic?.call(GleecMarketStage.connecting);
    // Reloaded accepts at most 32 password characters. 24 random bytes
    // encode as 32 characters and retain 192 bits of entropy.
    final password = _randomSecret(
      this.engine == GleecMarketEngine.reloadedPreview ? 24 : 32,
    );
    final engine = WindowsKdfSupervisor(
      config: LocalConfig(https: false, rpcPassword: password, port: port),
      logCallback: _supervisorDiagnostic,
      executableName: _executableName,
      temporaryDirectory: _secureDirectory,
      launch: (_) => _launch(password),
    );
    _engine = engine;
    try {
      if (await engine.kdfMain({}) != KdfStartupResult.ok) {
        throw StateError('6133 engine unavailable');
      }
      await _settings?.delete();
      _settings = null;
      onDiagnostic?.call(GleecMarketStage.ready);
    } catch (_) {
      onDiagnostic?.call(GleecMarketStage.failed);
      await _release();
      rethrow;
    }
  }

  Future<(Process, Directory)> _launch(String password) async {
    final exe = File(p.join(_binaryDirectory, _executableName)).absolute;
    if (!p.equals(await exe.resolveSymbolicLinks(), exe.path) ||
        (await sha256.bind(exe.openRead()).first).toString() !=
            _executableHash) {
      throw StateError('6133 executable identity mismatch');
    }
    await WindowsKdfEndpoint.requireNoExistingProcess(exe.path);
    final seeds =
        jsonDecode(await rootBundle.loadString('$_assets/seed_nodes.json'))
            as List;
    final hosts = seeds
        .where((entry) => entry['netid'] == 6133)
        .map((entry) => entry['host'] as String)
        .toList();
    if (hosts.isEmpty) throw StateError('6133 seeds unavailable');
    final coins = await rootBundle.loadString('$_assets/coins.json');
    final dir = await (await _secureDirectory()).createTemp('market-6133-');
    try {
      final conf = File(p.join(dir.path, 'market.json'));
      final catalog = File(p.join(dir.path, 'coins.json'));
      await catalog.writeAsString(coins, flush: true);
      await conf.writeAsString(
        jsonEncode({
          'gui': 'LitecoinCashDEXNext',
          'netid': 6133,
          'seednodes': hosts,
          'rpcip': '127.0.0.1',
          'rpc_local_only': true,
          'rpcport': port,
          'rpc_password': password,
          'passphrase': _randomSecret(),
          'dbdir': p.join(dir.path, 'DB'),
          'userhome': dir.path,
          'i_am_seed': false,
        }),
        flush: true,
      );
      _settings = conf;
      final child = await Process.start(
        exe.path,
        [],
        workingDirectory: dir.path,
        environment: {'MM_CONF_PATH': conf.path, 'MM_COINS_PATH': catalog.path},
      );
      return (child, dir);
    } catch (_) {
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  Future<int> peers() async {
    await connect();
    final r = await _engine!.mm2Rpc({'method': 'get_directly_connected_peers'});
    return (r['result'] as Map).length;
  }

  Future<Map<String, dynamic>> _query(
    String method,
    Map<String, dynamic> params,
  ) async {
    await connect();
    final current = _engine!;
    onDiagnostic?.call(GleecMarketStage.peers);
    for (var attempt = 0; ; attempt++) {
      if (appShutdown.isClosing || !identical(current, _engine))
        throw StateError('6133 connection closed');
      final peers = await current.mm2Rpc({
        'method': 'get_directly_connected_peers',
      });
      if ((peers['result'] as Map).isNotEmpty) break;
      if (attempt >= 8) throw StateError('Waiting for 6133 peers');
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    onDiagnostic?.call(
      method == 'orderbook'
          ? GleecMarketStage.orderbook
          : GleecMarketStage.bestOrders,
    );
    try {
      final result = await current.mm2Rpc({
        'mmrpc': '2.0',
        'method': method,
        'params': params,
      });
      onDiagnostic?.call(GleecMarketStage.complete);
      return result;
    } catch (_) {
      onDiagnostic?.call(GleecMarketStage.failed);
      rethrow;
    }
  }

  Future<rpc.OrderbookResponse> book(String base, String rel) async =>
      rpc.OrderbookResponse.parse(
        await _query('orderbook', {'base': base, 'rel': rel}),
      );

  Future<rpc.BestOrdersResponse> best(
    String coin, {
    required bool buy,
    String? volume,
  }) async => rpc.BestOrdersResponse.parse(
    await _query('best_orders', {
      'coin': coin,
      'action': buy ? 'buy' : 'sell',
      'request_by': volume == null
          ? {'type': 'number', 'value': 5}
          : {'type': 'volume', 'value': volume},
    }),
  );

  Future<void> stop() =>
      _stopping ??= _stop().whenComplete(() => _stopping = null);
  Future<void> _stop() async {
    try {
      await _starting;
    } catch (_) {
      /* Startup already attempted cleanup. */
    }
    await _release();
  }

  Future<void> _release() async {
    final engine = _engine;
    if (engine == null) return;
    onDiagnostic?.call(GleecMarketStage.stopping);
    final result = await engine.kdfStop();
    if (result != StopStatus.ok && result != StopStatus.notRunning) {
      throw StateError('6133 shutdown unconfirmed');
    }
    engine.dispose();
    _engine = null;
    onDiagnostic?.call(GleecMarketStage.stopped);
    _settings = null;
  }
}
