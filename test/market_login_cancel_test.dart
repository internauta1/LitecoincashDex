import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart'
    show KomodoDefiSdk, OrderbookEvent;
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rational/rational.dart';
import 'package:web_dex/bloc/dex_tab_bar/dex_tab_bar_bloc.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/market_maker_bot_order_list_repository.dart';
import 'package:web_dex/blocs/orderbook_bloc.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/mm2/mm2_api/mm2_api.dart';
import 'package:web_dex/mm2/mm2.dart' show Mm2RpcClient;
import 'package:web_dex/mm2/mm2_api/rpc/my_orders/my_orders_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/cancel_order/cancel_order_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/my_recent_swaps/my_recent_swaps_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/my_recent_swaps/my_recent_swaps_response.dart';
import 'package:web_dex/model/my_orders/my_order.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';
import 'package:web_dex/services/orders_service/my_orders_service.dart';

class _Engine extends Mock implements IKdfOperations {}

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Client extends Mock implements ApiClient {}

class _Local extends Mock implements KomodoDefiLocalAuth {}

class _Api extends Mock implements Mm2Api {}

class _Rpc extends Mock implements Mm2RpcClient {}

class _Orders extends Mock implements MyOrdersService {}

class _BotOrders extends Mock implements MarketMakerBotOrderListRepository {}

const a = '12345678-1234-1234-1234-123456789abc';
const b = '87654321-4321-4321-4321-cba987654321';
MyOrder order(String id) => MyOrder(
  base: 'LCC',
  rel: 'LTC',
  orderType: TradeSide.maker,
  baseAmount: Rational.one,
  relAmount: Rational.one,
  uuid: id,
  createdAt: 123,
  cancelable: true,
);
Future<void> flush() => Future<void>.delayed(Duration.zero);

Map<String, dynamic> book() => {
  'mmrpc': '2.0',
  'result': {
    'base': 'LCC',
    'rel': 'LTC',
    'timestamp': 123,
    'num_asks': 2,
    'num_bids': 0,
    'asks': [
      for (final id in [a, b])
        {
          'uuid': id,
          'price': {'decimal': '0.01'},
          'base_max_volume': {'decimal': '1'},
        },
    ],
    'bids': <dynamic>[],
  },
};

void main() {
  setUpAll(() {
    registerFallbackValue(MyRecentSwapsRequest());
    registerFallbackValue(CancelOrderRequest(uuid: a));
  });

  for (final mode in ['login', 'guest', 'logout', 'secondary down']) {
    test(
      'Background market startup, $mode, no Swap screen or writes',
      () async {
        final first = _Engine(), second = _Engine();
        final hold = Completer<void>();
        final requests = <_Engine, List<String>>{first: [], second: []};
        final passwords = <String>[];
        for (final engine in [first, second]) {
          when(() => engine.isRunning()).thenAnswer((_) async => false);
          when(() => engine.kdfStop()).thenAnswer((_) async => StopStatus.ok);
          when(
            () => engine.kdfMain(any(), logLevel: any(named: 'logLevel')),
          ).thenAnswer((_) async {
            if (engine == second && mode == 'secondary down') {
              throw StateError('offline');
            }
            return KdfStartupResult.ok;
          });
          when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
            final req = inv.positionalArguments.single as Map;
            passwords.add('${engine == first ? 1 : 2}/${req['userpass']}');
            final method = req['method'];
            if (method == 'my_orders') {
              requests[engine]!.add(method);
              await hold.future;
              final rel = engine == first ? 'DASH' : 'BCH';
              return {
                'result': {
                  'maker_orders': {
                    a: {'base': 'LCC', 'rel': rel},
                    b: {'base': 'LTC', 'rel': 'LCC'},
                  },
                  'taker_orders': {
                    a: {
                      'request': {'base': rel, 'rel': 'LCC'},
                    },
                  },
                },
              };
            }
            requests[engine]!.add(
              '$method/${req['params']?['base']}/${req['params']?['rel']}',
            );
            return book();
          });
        }
        final ops = ParallelMarketOperations(
          first,
          second,
          LocalConfig(https: false, port: 17994, rpcPassword: 'fixture2'),
          removeStartupFile: () async {},
        );
        await ops.kdfMain({
          if (mode != 'guest') 'wallet_name': 'fixture',
          'rpc_password': 'fixture1',
          'enable_hd': true,
          'allow_registrations': false,
        });
        if (mode == 'logout') await ops.kdfStop();
        hold.complete();
        await flush();
        expect(ops.market, DexNetwork.komodo);
        for (final engine in [first, second]) {
          final expected = <String>[
            if (mode != 'guest' &&
                !(mode == 'secondary down' && engine == second)) ...[
              'my_orders',
              if (mode != 'logout') ...[
                'orderbook/LCC/LTC',
                engine == first ? 'orderbook/LCC/DASH' : 'orderbook/LCC/BCH',
              ],
            ],
          ];
          expect(requests[engine], expected);
        }
        expect(
          passwords.toSet().difference({'1/fixture1', '2/fixture2'}),
          isEmpty,
        );
        ops.dispose();
      },
    );
  }
  for (final net in DexNetwork.values) {
    group('$net authenticated market', () {
      late TradingEntitiesBloc trading;
      late OrderbookBloc books;
      late _Sdk sdk;
      late _Api api;
      late _Orders orders;
      late _Client client;
      late KdfUser? user;
      late StreamController<KdfUser?> users;
      late StreamController<OrderbookEvent> events;
      late Completer<MyRecentSwapsResponse?> history;
      late Completer<Map<String, dynamic>> cancel;
      late int writes;
      final session = DexNetworkSession.instance;

      setUp(() async {
        session
          ..network = net
          ..parallel = true
          ..transition = (_) async {};
        sdk = _Sdk();
        api = _Api();
        orders = _Orders();
        client = _Client();
        user = null;
        writes = 0;
        final local = _Local();
        users = StreamController<KdfUser?>.broadcast(sync: true);
        events = StreamController<OrderbookEvent>.broadcast();
        history = Completer<MyRecentSwapsResponse?>();
        cancel = Completer<Map<String, dynamic>>();
        when(() => sdk.auth).thenReturn(local);
        when(() => local.currentUser).thenAnswer((_) async => user);
        when(() => local.watchCurrentUser()).thenAnswer((_) => users.stream);
        when(() => sdk.client).thenReturn(client);
        when(() => client.executeRpc(any())).thenAnswer((inv) async {
          final req = inv.positionalArguments.single as Map;
          if (req['method'] == 'orderbook') return book();
          return {
            'mmrpc': '2.0',
            'result': {
              'wallet_names': ['fixture'],
              'activated_wallet': user?.walletId.name,
            },
          };
        });
        when(
          () => sdk.subscribeToOrderbook(base: 'LCC', rel: 'LTC'),
        ).thenAnswer((_) async => events.stream.listen((_) {}));
        when(
          () => orders.getOrdersForVerifiedWallet(),
        ).thenAnswer((_) async => [order(a), order(b)]);
        when(
          () => api.getMyRecentSwaps(any()),
        ).thenAnswer((_) => history.future);
        when(
          () => api.cancelOrder(
            any(),
            beforeMutation: any(named: 'beforeMutation'),
          ),
        ).thenAnswer((inv) async {
          final before =
              inv.namedArguments[#beforeMutation] as Future<void> Function();
          await before();
          writes++;
          return cancel.future;
        });
        trading = TradingEntitiesBloc(sdk, api, orders)..runUpdate();
        books = OrderbookBloc(sdk: sdk, trading: trading);
        await flush();
        verifyNever(() => orders.getOrdersForVerifiedWallet());
        user = KdfUser(
          isBip39Seed: true,
          walletId: WalletId.fromName(
            'fixture',
            const AuthOptions(derivationMethod: DerivationMethod.hdWallet),
          ),
        );
        users.add(user);
        await flush();
      });

      tearDown(() async {
        if (!history.isCompleted) history.complete(null);
        await books.dispose();
        trading.dispose();
        await users.close();
        await events.close();
        session
          ..parallel = false
          ..network = DexNetwork.komodo
          ..transition = null;
      });

      test(
        'an order read failure does not suppress history or confirm zero',
        () async {
          history.complete(null);
          await flush();
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenThrow(const FormatException());
          when(() => api.getMyRecentSwaps(any())).thenAnswer(
            (_) async => MyRecentSwapsResponse.fromJson({
              'result': {'swaps': []},
            }),
          );
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          expect(trading.ordersStatus, MarketReadStatus.unavailable);
          expect(trading.historyStatus, MarketReadStatus.ready);
          expect(trading.myOrders, isEmpty);
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => []);
          when(
            () => api.getMyRecentSwaps(any()),
          ).thenThrow(const FormatException());
          await trading.fetch();
          expect(trading.ordersStatus, MarketReadStatus.ready);
          expect(trading.historyStatus, MarketReadStatus.unavailable);
          expect(writes, 0);
        },
      );

      test(
        'real snapshot parser receives 163 orders without a second auth queue',
        () async {
          final rpc = _Rpc();
          final gate = Completer<bool>();
          when(() => rpc.isSignedIn()).thenAnswer((_) => gate.future);
          final claims = <String>[];
          when(() => rpc.call(any())).thenAnswer((call) async {
            final request = call.positionalArguments.single;
            if (request is! MyOrdersRequest) {
              return {
                'result': {'swaps': []},
              };
            }
            claims.add(request.method);
            final rows = <String, dynamic>{};
            for (var i = 0; i < 163; i++) {
              final id =
                  '12345678-1234-1234-1234-${i.toString().padLeft(12, '0')}';
              rows[id] = {
                'uuid': id,
                'base': 'LCC',
                'rel': 'LTC',
                'price': '0.000035',
                'available_amount': '2.25',
                'max_base_vol': '2.25',
                'min_base_vol': '0.1',
                'created_at': 1700000000000 + i,
                'cancellable': true,
              };
            }
            return {
              'result': {'maker_orders': rows, 'taker_orders': {}},
            };
          });
          final realApi = Mm2Api(mm2: rpc, sdk: sdk);
          final service = MyOrdersService(realApi);
          final snapshot = TradingEntitiesBloc(sdk, realApi, service);
          try {
            await flush();
            await snapshot.fetch().timeout(const Duration(seconds: 3));
            expect(claims, ['my_orders']);
            expect(snapshot.myOrders, hasLength(163));
            expect(snapshot.ordersStatus, MarketReadStatus.ready);
            verifyNever(() => rpc.isSignedIn());
            gate.complete(false);
            expect(await service.getOrders(), isNull);
            expect(claims, hasLength(1));
          } finally {
            if (!gate.isCompleted) gate.complete(false);
            snapshot.dispose();
            await realApi.dispose();
          }
        },
      );

      test(
        'order retry is independent of pending history and merges concurrent taps',
        () async {
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => null);
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          expect(trading.ordersStatus, MarketReadStatus.unavailable);
          expect(trading.historyStatus, MarketReadStatus.loading);
          final pending = Completer<List<MyOrder>?>();
          var calls = 0;
          when(() => orders.getOrdersForVerifiedWallet()).thenAnswer((_) {
            calls++;
            return pending.future;
          });
          final read = trading.retryOrders();
          await trading.retryOrders();
          await flush();
          expect(calls, 1);
          pending.complete([order(b)]);
          await read;
          expect(trading.ordersStatus, MarketReadStatus.ready);
          expect(trading.myOrders.single.uuid, b);
          expect(trading.historyStatus, MarketReadStatus.loading);
          expect(writes, 0);
        },
      );

      test(
        'late order retry cannot overwrite orders from another network',
        () async {
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => null);
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          final pending = Completer<List<MyOrder>?>();
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) => pending.future);
          final read = trading.retryOrders();
          await flush();
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => [order(b)]);
          await session.select(net);
          await flush();
          pending.complete([order(a)]);
          await read;
          expect(trading.myOrders.single.uuid, b);
          expect(writes, 0);
        },
      );

      test(
        'automatic retry restores orders before a pending history completes',
        () async {
          var calls = 0;
          when(() => orders.getOrdersForVerifiedWallet()).thenAnswer((_) async {
            if (++calls == 1) return null;
            return [order(b)];
          });
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          expect(trading.ordersStatus, MarketReadStatus.unavailable);
          await trading.outMyOrders
              .firstWhere((rows) => rows.length == 1)
              .timeout(const Duration(seconds: 5));
          expect(trading.historyStatus, MarketReadStatus.loading);
          expect(trading.ordersStatus, MarketReadStatus.ready);
          expect(calls, 2);
          expect(writes, 0);
        },
      );

      test('an unreadable order is never presented as zero orders', () async {
        final rpc = _Rpc();
        final realApi = Mm2Api(mm2: rpc, sdk: sdk);
        addTearDown(realApi.dispose);
        final service = MyOrdersService(realApi);
        when(() => rpc.call(any())).thenAnswer(
          (_) async => {
            'result': {
              'maker_orders': {
                a: {'base': 'BAD ROW'},
              },
              'taker_orders': {},
            },
          },
        );
        expect(await service.getOrdersForVerifiedWallet(), isNull);
        when(() => rpc.call(any())).thenAnswer(
          (_) async => {
            'result': {'maker_orders': {}, 'taker_orders': {}},
          },
        );
        expect(await service.getOrdersForVerifiedWallet(), isEmpty);
      });

      test('slow orders do not hold up the history counter', () async {
        history.complete(null);
        await flush();
        final pending = Completer<List<MyOrder>?>();
        when(
          () => orders.getOrdersForVerifiedWallet(),
        ).thenAnswer((_) => pending.future);
        when(() => api.getMyRecentSwaps(any())).thenAnswer(
          (_) async => MyRecentSwapsResponse.fromJson({
            'result': {'swaps': []},
          }),
        );
        final fetch = trading.fetch();
        await flush();
        expect(trading.historyStatus, MarketReadStatus.ready);
        pending.complete(null);
        await fetch;
        expect(trading.myOrders, hasLength(2));
        expect(trading.ordersStatus, MarketReadStatus.stale);
        expect(writes, 0);
      });

      test(
        'history retries a failed first page and preserves a good snapshot',
        () async {
          expect(trading.historyStatus, MarketReadStatus.loading);
          history.complete(null);
          await flush();
          expect(trading.historyStatus, MarketReadStatus.unavailable);
          final response = MyRecentSwapsResponse.fromJson({
            'result': {
              'swaps': [
                {
                  'uuid': a,
                  'events': [],
                  'success_events': ['Finished'],
                  'error_events': [],
                },
              ],
            },
          });
          when(
            () => api.getMyRecentSwaps(any()),
          ).thenAnswer((_) async => response);
          await trading.fetch();
          expect(trading.historyStatus, MarketReadStatus.ready);
          when(() => api.getMyRecentSwaps(any())).thenAnswer((_) async => null);
          await trading.fetch();
          expect(trading.historyStatus, MarketReadStatus.stale);
          expect(trading.swaps.single.uuid, a);
          expect(
            verify(
              () => api.getMyRecentSwaps(captureAny()),
            ).captured.cast<MyRecentSwapsRequest>().map((r) => r.limit),
            [1000, 1000, 250],
          );
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          expect(trading.swaps, isEmpty);
          expect(trading.historyStatus, MarketReadStatus.unavailable);
          expect(writes, 0);
        },
      );

      test(
        'reopening Swap replaces an older confirmed zero with 163 orders and 62 swaps',
        () async {
          history.complete(
            MyRecentSwapsResponse.fromJson({
              'result': {'swaps': []},
            }),
          );
          await flush();
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => []);
          await trading.fetch();
          expect(trading.myOrders, isEmpty);
          expect(trading.swaps, isEmpty);
          expect(trading.ordersStatus, MarketReadStatus.ready);
          expect(trading.historyStatus, MarketReadStatus.ready);
          final pending = Completer<MyRecentSwapsResponse?>();
          when(
            () => api.getMyRecentSwaps(any()),
          ).thenAnswer((_) => pending.future);
          when(() => orders.getOrdersForVerifiedWallet()).thenAnswer(
            (_) async => List.generate(163, (i) => order('order-$i')),
          );
          // Beyond the short view debounce and well before the 10s poll.
          await Future<void>.delayed(const Duration(milliseconds: 2100));
          final tabs = DexTabBarBloc(sdk, trading, _BotOrders())
            ..add(const ListenToOrdersRequested());
          addTearDown(tabs.close);
          await flush();
          expect(tabs.state.orderLabel, '163');
          expect(tabs.state.historyLabel, '…');
          pending.complete(
            MyRecentSwapsResponse.fromJson({
              'result': {
                'swaps': [
                  for (var i = 0; i < 62; i++)
                    {
                      'uuid': 'swap-$i',
                      'events': [
                        {
                          'event': {'type': 'Finished'},
                          'timestamp': i + 1,
                        },
                      ],
                      'success_events': ['Finished'],
                      'error_events': [],
                    },
                ],
              },
            }),
          );
          await flush();
          expect(tabs.state.historyLabel, '62');
          expect(tabs.state.progressLabel, '0');
          expect(writes, 0);
        },
      );

      test(
        'opening the DEX retries an unavailable snapshot without waiting for the timer',
        () async {
          history.complete(null);
          await flush();
          expect(trading.historyStatus, MarketReadStatus.unavailable);
          verify(() => orders.getOrdersForVerifiedWallet()).called(1);
          final next = Completer<MyRecentSwapsResponse?>();
          when(
            () => api.getMyRecentSwaps(any()),
          ).thenAnswer((_) => next.future);
          when(
            () => orders.getOrdersForVerifiedWallet(),
          ).thenAnswer((_) async => []);
          final tabs = DexTabBarBloc(sdk, trading, _BotOrders())
            ..add(const ListenToOrdersRequested());
          addTearDown(tabs.close);
          await flush();
          expect(tabs.state.orderLabel, '0');
          verify(() => orders.getOrdersForVerifiedWallet()).called(1);
          tabs
            ..add(const TabChanged(2))
            ..add(const TabChanged(3));
          await flush();
          verifyNever(() => orders.getOrdersForVerifiedWallet());
          next.complete(
            MyRecentSwapsResponse.fromJson({
              'result': {'swaps': []},
            }),
          );
          await flush();
          expect(tabs.state.historyLabel, '0');
          expect(tabs.state.progressLabel, '0');
          tabs.add(const TabChanged(1));
          await flush();
          verifyNever(() => orders.getOrdersForVerifiedWallet());
          expect(writes, 0);
        },
      );

      test(
        'switching tabs retries a failed read and never revives a signed out wallet',
        () async {
          final tabs = DexTabBarBloc(sdk, trading, _BotOrders())
            ..add(const ListenToOrdersRequested());
          addTearDown(tabs.close);
          await flush();
          verify(() => orders.getOrdersForVerifiedWallet()).called(1);
          history.complete(null);
          await flush();
          expect(tabs.state.historyLabel, '—');
          when(() => api.getMyRecentSwaps(any())).thenAnswer(
            (_) async => MyRecentSwapsResponse.fromJson({
              'result': {
                'swaps': [
                  {
                    'uuid': a,
                    'events': [
                      {
                        'event': {'type': 'Finished'},
                        'timestamp': 1,
                      },
                    ],
                    'success_events': ['Finished'],
                    'error_events': [],
                  },
                ],
              },
            }),
          );
          tabs.add(const TabChanged(3));
          await flush();
          expect(tabs.state.historyLabel, '1');
          expect(tabs.state.progressLabel, '0');
          verify(() => orders.getOrdersForVerifiedWallet()).called(1);
          user = null;
          users.add(null);
          tabs.add(const TabChanged(2));
          await flush();
          verifyNever(() => orders.getOrdersForVerifiedWallet());
          expect(tabs.state.orderLabel, '…');
          expect(tabs.state.historyLabel, '…');
          expect(writes, 0);
        },
      );

      test(
        'login populates orders before history and before opening Swap',
        () async {
          verify(() => orders.getOrdersForVerifiedWallet()).called(1);
          expect(trading.myOrders, hasLength(2));
          final tabs = DexTabBarBloc(sdk, trading, _BotOrders())
            ..add(const ListenToOrdersRequested());
          await flush();
          expect(tabs.state.orderLabel, '2');
          expect(tabs.state.historyLabel, '…');
          history.complete(null);
          await flush();
          expect(tabs.state.historyLabel, '—');
          when(() => api.getMyRecentSwaps(any())).thenAnswer(
            (_) async => MyRecentSwapsResponse.fromJson({
              'result': {'swaps': []},
            }),
          );
          await trading.fetch();
          await flush();
          expect(tabs.state.historyLabel, '0');
          final count = tabs.state.ordersCount;
          await tabs.close();
          expect(count, 2);
          expect(writes, 0);
        },
      );

      test(
        'cancel once, remove on success, resist stale book, orders and stream',
        () async {
          final results = <OrderbookResult?>[];
          final stream = books
              .getOrderbookStream('LCC', 'LTC')
              .listen(results.add);
          addTearDown(stream.cancel);
          await flush();
          expect(results.last?.response?.asks, hasLength(2));
          final one = trading.cancelOrder(a);
          final two = trading.cancelOrder(a.toUpperCase());
          await flush();
          expect(writes, 1);
          expect(trading.myOrders, hasLength(2));
          cancel.complete({'result': 'success'});
          expect(await one, isNull);
          expect(await two, isNull);
          await flush();
          expect(trading.myOrders.single.uuid, b);
          expect(results.last?.response?.asks.single.uuid, b);
          expect(results.last?.response?.numAsks, 1);
          history.complete(null);
          await trading.fetch();
          books.refresh('LCC', 'LTC');
          await flush();
          expect(trading.myOrders.single.uuid, b);
          expect(results.last?.response?.asks.single.uuid, b);
          if (net == DexNetwork.komodo) {
            events.add(
              OrderbookEvent.fromJson({
                'base': 'LCC',
                'rel': 'LTC',
                'bids': [
                  for (final id in [a, b])
                    {'uuid': id, 'price': '1', 'max_volume': '1'},
                ],
                'asks': <dynamic>[],
              }),
            );
            await flush();
            expect(results.last?.response?.bids.single.uuid, b);
          }
          await session.select(
            net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          );
          await flush();
          expect(trading.myOrders, hasLength(2));
          await session.select(net);
          await flush();
          expect(trading.myOrders.single.uuid, b);
        },
      );

      test('failed or unconfirmed cancellation preserves the row', () async {
        for (final result in <Map<String, dynamic>>[
          {'error': 'matching'},
          {},
        ]) {
          cancel = Completer<Map<String, dynamic>>()..complete(result);
          expect(await trading.cancelOrder(a), isNotNull);
          expect(trading.myOrders, hasLength(2));
          expect(trading.wasCancelled(a), isFalse);
        }
      });

      test(
        'late confirmation after re-login cannot affect the new session',
        () async {
          final pending = trading.cancelOrder(a);
          await flush();
          expect(writes, 1);
          users.add(null);
          users.add(user);
          await flush();
          cancel.complete({'result': 'success'});
          expect(await pending, isNotNull);
          expect(trading.myOrders, hasLength(2));
          expect(trading.wasCancelled(a), isFalse);
        },
      );
    });
  }
}
