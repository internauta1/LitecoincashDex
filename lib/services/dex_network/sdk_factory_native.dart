import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart'
    show EthWithTokensActivationParams;
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:komodo_defi_framework/src/native/windows_kdf_endpoint.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_factory.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_local_executable.dart';
import 'package:komodo_defi_framework/src/operations/kdf_operations_native.dart'
    show prepareWindows8762KdfTemp;
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_type_utils.dart';
import 'package:path/path.dart' as p;
import '../gleec_market.dart';
import 'network_operations.dart';
import 'parallel_market_operations.dart';
import 'encrypted_wallet_copy.dart';
import 'network_session.dart';
import 'secondary_coin_catalog.dart';

KomodoDefiSdk createTradingSdk({
  required KomodoDefiSdkConfig config,
  required void Function(String) onLog,
}) {
  if (!Platform.isWindows) return KomodoDefiSdk(config: config, onLog: onLog);
  final host = LocalConfig(
    https: false,
    rpcPassword: SecurityUtils.generatePasswordSecure(32),
  );
  final original = createKdfOperations(hostConfig: host, logCallback: onLog);
  final originalStreams = WindowsKdfEndpoint.streams[host]!;
  const publicDual =
      bool.fromEnvironment('LCC_NEXT_WINDOWS_8762') &&
      bool.fromEnvironment('LCC_NEXT_DUAL_NETWORK') &&
      !bool.fromEnvironment('LCC_NEXT_ISOLATED');
  const manual =
      bool.fromEnvironment('LCC_NEXT_DUAL_MANUAL') &&
      bool.fromEnvironment('LCC_NEXT_PRIVATE_MANUAL_TEST') &&
      !bool.fromEnvironment('LCC_NEXT_WALLET_ONLY_TEST');
  const parallel =
      publicDual ||
      bool.fromEnvironment('LCC_NEXT_ISOLATED') &&
          (manual || bool.fromEnvironment('LCC_NEXT_WALLET_ONLY_TEST')) &&
          !bool.fromEnvironment('LCC_NEXT_FULL_TEST');
  final secondaryHost = parallel
      ? LocalConfig(
          https: false,
          port: publicDual ? 17884 : 17994,
          rpcPassword: SecurityUtils.generatePasswordSecure(32),
        )
      : host;
  final launcher = _GleecSessionLauncher(secondaryHost);
  final gleec = WindowsKdfSupervisor(
    config: secondaryHost,
    logCallback: onLog,
    executableName: GleecMarket.binaryName,
    temporaryDirectory: prepareWindows8762KdfTemp,
    launch: launcher.launch,
  );
  if (parallel) {
    final transport = ParallelMarketOperations(
      original,
      gleec,
      secondaryHost,
      removeStartupFile: launcher.removeStartupSecret,
      platformParams: (ticker) async {
        final config =
            jsonDecode(
                  await rootBundle.loadString(
                    'packages/komodo_defi_framework/assets/config/coins_config.json',
                  ),
                )
                as Map;
        final entry = config[ticker];
        if (entry is! Map<String, dynamic> ||
            entry['coin'] != ticker ||
            entry['protocol']?['type'] != 'ETH' ||
            entry['wallet_only'] == true) {
          throw StateError('Missing platform configuration');
        }
        return EthWithTokensActivationParams.fromJson(entry).toRpcParams();
      },
      testMarket: manual && const bool.fromEnvironment('LCC_NEXT_DOC_TRIAL'),
      nativeBot: originalBotEnabled,
      reviewedManualOrder: (manual || publicDual)
          ? DexNetworkSession.instance.reviewedHere
          : null,
      onMarketDiagnostic: onLog,
      onStartupDuration: (network, elapsed) => onLog(
        'market startup netid=${network.netId} elapsed_ms=${elapsed.inMilliseconds}',
      ),
    );
    final sdk = KomodoDefiSdk.fromFramework(
      KomodoDefiFramework.createWithOperations(
        hostConfig: host,
        kdfOperations: transport,
        externalLogger: onLog,
      ),
      host: host,
      config: config,
      onLog: onLog,
    );
    DexNetworkSession.instance
      ..botReserved = (() => transport.botReserved)
      ..verifyUpdateSafety = (() => transport.checkUpdateSafety(host.rpcPassword))
      ..parallel = true
      ..transition = transport.select
      ..warmup = null;
    return sdk;
  }
  final gleecStreams = WindowsKdfEndpoint.streams[host]!;
  final operations = NetworkOperations(
    {DexNetwork.komodo: original, DexNetwork.gleec: gleec},
    afterStart: (network) async {
      if (network == DexNetwork.gleec) await launcher.removeStartupSecret();
    },
  );
  host.supervisedVersion = operations.version;
  WindowsKdfEndpoint.streams[host] = () {
    final generation = operations.generation;
    final (client, valid) = (operations.network == DexNetwork.komodo
        ? originalStreams
        : gleecStreams)();
    return (client, () => generation == operations.generation && valid());
  };
  final framework = KomodoDefiFramework.createWithOperations(
    hostConfig: host,
    kdfOperations: operations,
    externalLogger: onLog,
  );
  final sdk = KomodoDefiSdk.fromFramework(
    framework,
    host: host,
    config: config,
    onLog: onLog,
  );
  DexNetworkSession.instance.transition = (target) async {
    if (await sdk.auth.isSignedIn())
      throw StateError('Log out before changing the trading network');
    await GleecMarket.instance.stop();
    await sdk.disconnectStreaming();
    // The auth transition invalidates balances, activations and cached identity.
    await sdk.auth.signOut();
    await operations.select(target, signedIn: sdk.auth.isSignedIn);
    // No seed/password is retained or forwarded by the application.
    // Login will use the SDK's existing wallet/password flow on this engine.
  };
  DexNetworkSession.instance.warmup = () async {
    await sdk.auth.getUsers();
  };
  return sdk;
}

class _GleecSessionLauncher {
  _GleecSessionLauncher(this.host);
  final LocalConfig host;
  File? _settings;
  Future<void> removeStartupSecret() async {
    await _settings?.delete();
    _settings = null;
  }

  Future<(Process, Directory)> launch(Map<String, dynamic> params) async {
    if (params['rpcport'] != host.port ||
        params['rpc_password'] != host.rpcPassword ||
        params['rpc_local_only'] != true)
      throw StateError('Unexpected 6133 RPC configuration');
    final home = params['userhome'];
    final db = params['dbdir'];
    if (home is! String ||
        db is! String ||
        !p.isAbsolute(home) ||
        !p.isAbsolute(db)) {
      throw StateError('6133 session directories unavailable');
    }
    final homeDir = Directory(home);
    if (!p.equals(
      await homeDir.resolveSymbolicLinks(),
      homeDir.absolute.path,
    )) {
      throw StateError('Redirected 6133 session directory');
    }
    final exe = File(
      p.join(p.dirname(Platform.resolvedExecutable), GleecMarket.binaryName),
    );
    if (!p.equals(await exe.resolveSymbolicLinks(), exe.absolute.path) ||
        (await sha256.bind(exe.openRead()).first).toString() !=
            GleecMarket.binaryHash) {
      throw StateError('6133 executable identity mismatch');
    }
    await WindowsKdfEndpoint.requireNoExistingProcess(exe.path);
    final seedJson =
        jsonDecode(
              await rootBundle.loadString(
                'packages/komodo_defi_framework/assets/config/seed_nodes.json',
              ),
            )
            as List;
    final seeds = seedJson
        .where((s) => s['netid'] == 6133)
        .map((s) => s['host'] as String)
        .toList();
    if (seeds.isEmpty) throw StateError('6133 seed nodes unavailable');
    final dbParent = Directory(db);
    if (!await dbParent.exists() ||
        !p.equals(
          await dbParent.resolveSymbolicLinks(),
          dbParent.absolute.path,
        )) {
      throw StateError('Redirected or missing KDF database directory');
    }
    final authenticated = params['wallet_name'] is String;
    final networkDb = Directory(
      p.join(db, authenticated ? 'network-6133' : 'market-6133'),
    );
    if (await FileSystemEntity.type(networkDb.path, followLinks: false) !=
            FileSystemEntityType.notFound &&
        (!await networkDb.exists() ||
            !p.equals(
              await networkDb.resolveSymbolicLinks(),
              networkDb.absolute.path,
            ))) {
      throw StateError('Redirected 6133 database directory');
    }
    // Public market startup has no wallet and needs no wallet files.
    if (authenticated) {
      await prepare6133WalletCopies(dbParent);
    } else {
      // Keep anonymous storage separate: creating the authenticated root here
      // with default permissions would defeat its required protected ACL.
      await networkDb.create();
    }
    final directory = await (await prepareWindows8762KdfTemp()).createTemp(
      'session-6133-',
    );
    try {
      final settings = Map<String, dynamic>.of(params)..remove('coins');
      settings.addAll({
        'netid': 6133,
        'seednodes': seeds,
        'rpcip': '127.0.0.1',
        'rpc_local_only': true,
        'dbdir': networkDb.path,
      });
      final catalog = File(p.join(directory.path, 'coins.json'));
      await catalog.writeAsString(
        jsonEncode(secondaryCoinCatalog(params['coins'] as List)),
        flush: true,
      );
      final config = File(p.join(directory.path, 'session.json'));
      await config.writeAsString(jsonEncode(settings), flush: true);
      _settings = config;
      final child = await Process.start(
        exe.path,
        [],
        workingDirectory: home,
        environment: {
          'MM_CONF_PATH': config.path,
          'MM_COINS_PATH': catalog.path,
        },
      );
      return (child, directory);
    } catch (_) {
      await directory.delete(recursive: true);
      _settings = null;
      rethrow;
    }
  }
}
