import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart' show KomodoDefiSdk;
import 'package:komodo_defi_types/komodo_defi_types.dart' show ApiClient;
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/dex_repository.dart';
import 'package:web_dex/blocs/orderbook_bloc.dart';
import 'package:web_dex/mm2/mm2_api/mm2_api.dart';
import 'package:web_dex/mm2/mm2_api/rpc/best_orders/best_orders_request.dart';
import 'package:web_dex/model/main_menu_value.dart';
import 'package:web_dex/router/state/routing_state.dart';
import 'package:web_dex/services/dex_network/market_quotes.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';

class _Engine extends Mock implements IKdfOperations {}

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Api extends Mock implements ApiClient {}

class _Market extends Mock implements Mm2Api {}

void main() {
  const book = {
    'method': 'orderbook',
    'params': {'base': 'LCC', 'rel': 'LTC'},
  };
  const empty = {
    'result': {'asks': [], 'bids': []},
  };
  const failure = {
    'error_type': 'P2PSubscribeError',
    'error': 'private-fixture',
  };
  const offers = {
    'result': {
      'asks': [1],
      'bids': [],
    },
  };
  final diagnostics = <String>[];
  late _Engine first, second;
  late ParallelMarketOperations sessions;
  setUp(() async {
    diagnostics.clear();
    first = _Engine();
    second = _Engine();
    for (final engine in [first, second]) {
      when(() => engine.isRunning()).thenAnswer((_) async => false);
      when(
        () => engine.kdfMain(any(), logLevel: null),
      ).thenAnswer((_) async => KdfStartupResult.ok);
      when(() => engine.kdfStop()).thenAnswer((_) async => StopStatus.ok);
    }
    sessions = ParallelMarketOperations(
      first,
      second,
      LocalConfig(https: false, port: 17994, rpcPassword: 'fixture'),
      onMarketDiagnostic: diagnostics.add,
      removeStartupFile: () async {},
    );
    await sessions.kdfMain({});
  });

  for (final network in DexNetwork.values) {
    for (final method in ['orderbook', 'best_orders']) {
      test('$network $method retries only the original read', () async {
        await sessions.select(network);
        final engine = network == DexNetwork.komodo ? first : second;
        var attempts = 0;
        when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
          final sent = inv.positionalArguments.single as Map;
          expect(sent['method'], method);
          if (network == DexNetwork.gleec) expect(sent['userpass'], 'fixture');
          if (++attempts == 1) {
            return method == 'orderbook'
                ? failure
                : {
                    'error': {'error_type': 'P2PError'},
                  };
          }
          return offers;
        });
        final pending = sessions.mm2Rpc({...book, 'method': method});
        await Future<void>.delayed(Duration.zero);
        expect(await pending, offers);
        expect(attempts, 2);
        expect(diagnostics.single, contains('outcome=recovered'));
        expect(diagnostics.single, isNot(contains('fixture')));
        verifyNever(() => (engine == first ? second : first).mm2Rpc(any()));
      });
    }
  }

  for (final stop in [false, true]) {
    test('a retry is discarded on switch or logout (logout: $stop)', () async {
      await sessions.select(DexNetwork.gleec);
      when(() => second.mm2Rpc(any())).thenAnswer((_) async => failure);
      final done = expectLater(sessions.mm2Rpc(book), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      if (stop) {
        await sessions.kdfStop();
      } else {
        await sessions.select(DexNetwork.komodo);
        await sessions.select(DexNetwork.gleec);
      }
      await done;
      verify(() => second.mm2Rpc(any())).called(1);
      verifyNever(() => first.mm2Rpc(any()));
    });
  }

  test('disconnected GLEEC cannot masquerade as an empty book', () async {
    await sessions.select(DexNetwork.gleec);
    final calls = <String>[];
    when(() => second.mm2Rpc(any())).thenAnswer((inv) async {
      final req = inv.positionalArguments.single as Map;
      expect(req['userpass'], 'fixture');
      calls.add(req['method'] as String);
      if (req['method'] == 'get_directly_connected_peers') {
        return {'result': {}};
      }
      return calls.length < 3 ? failure : empty;
    });
    final done = expectLater(
      sessions.mm2Rpc(book),
      throwsA(
        isA<MarketPeersUnavailable>()
            .having((e) => e.disconnected, 'disconnected', isTrue)
            .having((e) => e.toString(), 'reason', contains('GLEEC 6133')),
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await done;
    expect(calls, [
      'orderbook',
      'orderbook',
      'orderbook',
      'get_directly_connected_peers',
    ]);
    verifyNever(() => first.mm2Rpc(any()));
  });

  test('empty book with connected peers is valid', () async {
    when(() => first.mm2Rpc(any())).thenAnswer((inv) async {
      final req = inv.positionalArguments.single as Map;
      if (req['method'] == 'orderbook') return empty;
      return {
        'result': {'peer': []},
      };
    });
    expect(await sessions.mm2Rpc(book), empty);
  });
  test('invalid coin errors and order mutations are never retried', () async {
    const invalid = {'error_type': 'NoSuchCoin', 'error': 'invalid'};
    when(() => first.mm2Rpc(any())).thenAnswer((_) async => invalid);
    expect(await sessions.mm2Rpc(book), invalid);
    verify(() => first.mm2Rpc(any())).called(1);
    await expectLater(
      readMarketQuotes(
        engine: first,
        network: DexNetwork.komodo,
        request: {'method': 'setprice'},
        current: () => true,
      ),
      throwsArgumentError,
    );
    verifyNever(() => first.mm2Rpc(any()));
  });
  testWidgets('hung quote expires without replaying a pending request', (
    tester,
  ) async {
    final pending = Completer<Map<String, dynamic>>();
    when(() => first.mm2Rpc(any())).thenAnswer((_) => pending.future);
    final done = expectLater(
      sessions.mm2Rpc(book),
      throwsA(isA<MarketPeersUnavailable>()),
    );
    await tester.pump(const Duration(seconds: 10));
    await done;
    pending.complete(offers);
    await tester.pump();
    verify(() => first.mm2Rpc(any())).called(1);
  });

  test('peer error crosses the SDK without exposing raw RPC details', () async {
    final sdk = _Sdk();
    final api = _Api();
    final session = DexNetworkSession.instance;
    session
      ..parallel = true
      ..network = DexNetwork.gleec;
    addTearDown(() {
      session
        ..parallel = false
        ..network = DexNetwork.komodo;
    });
    when(() => sdk.client).thenReturn(api);
    when(
      () => api.executeRpc(any()),
    ).thenThrow(const MarketPeersUnavailable(DexNetwork.gleec));
    final bloc = OrderbookBloc(sdk: sdk);
    addTearDown(bloc.dispose);
    final response = await bloc.getOrderbookStream('LCC', 'LTC').first;
    expect(response?.waitingForPeers, isTrue);
    expect(response?.error, contains('GLEEC 6133'));
  });
  test(
    'best orders distinguishes unreachable peers from no matching offers',
    () async {
      final api = _Market();
      final old = routingState;
      routingState = RoutingState()..selectedMenu = MainMenuValue.dex;
      addTearDown(() => routingState = old);
      final repo = DexRepository(api);
      final request = BestOrdersRequest(
        coin: 'LCC',
        action: 'sell',
        type: BestOrdersRequestType.number,
        number: 1,
      );
      when(() => api.getBestOrders(request)).thenAnswer(
        (_) async => {'error': 'Exception: No response from any peer'},
      );
      final unavailable = await repo.getBestOrders(request);
      expect(unavailable.error, isNotNull);
      expect(unavailable.result, isNull);
      when(
        () => api.getBestOrders(request),
      ).thenAnswer((_) async => {'result': {}});
      expect((await repo.getBestOrders(request)).error, isNotNull);
      when(() => api.getBestOrders(request)).thenAnswer(
        (_) async => {
          'result': {'orders': <String, dynamic>{}},
        },
      );
      final available = await repo.getBestOrders(request);
      expect(available.error, isNull);
      expect(available.result, isEmpty);
    },
  );
}
