import 'package:flutter/foundation.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:web_dex/services/dex_network/network_operations.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';

class _Engine extends Mock implements IKdfOperations {}

// A shared funding source with two independent mock order books. Amounts
// are integer base units. There are no network or signing operations here.
class _SimulatedWallet {
  int available = 4993;
  final open = <DexNetwork, Map<String, int>>{};
  final fills = <DexNetwork, List<String>>{};
  void place(DexNetwork network, String id, int amount, int fee) {
    final cost = amount + fee;
    if (amount <= 0 || fee < 0 || cost > available)
      throw StateError('Insufficient shared funds');
    final book = open.putIfAbsent(network, () => {});
    if (book.containsKey(id)) throw StateError('Duplicate order');
    available -= cost;
    book[id] = cost;
  }

  void fill(DexNetwork network, String id) {
    if (open[network]?.remove(id) == null)
      throw StateError('Order not on this network');
    fills.putIfAbsent(network, () => []).add(id);
  }
}

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
  const patchedBuild =
      bool.fromEnvironment('LCC_NEXT_WINDOWS_8762') &&
      bool.fromEnvironment('LCC_NEXT_VERIFIED_TOKEN_PAYMENTS');
  late _Engine first, second;
  late ParallelMarketOperations sessions;
  const login = {'wallet_name': 'synthetic', 'allow_registrations': false};
  setUp(() {
    first = _Engine();
    second = _Engine();
    for (final engine in [first, second]) {
      when(() => engine.isRunning()).thenAnswer((_) async => false);
      when(
        () => engine.kdfMain(any(), logLevel: any(named: 'logLevel')),
      ).thenAnswer((_) async => KdfStartupResult.ok);
      when(() => engine.kdfStop()).thenAnswer((_) async => StopStatus.ok);
      when(() => engine.mm2Rpc(any())).thenAnswer(
        (_) async => {'engine': engine == first ? 'first' : 'second'},
      );
    }
    sessions = ParallelMarketOperations(
      first,
      second,
      LocalConfig(
        https: false,
        port: 17994,
        rpcPassword: 'synthetic-secondary',
      ),
      removeStartupFile: () async {},
    );
  });
  test(
    'an unavailable secondary allows only reviewed primary cancellation',
    () async {
      final ui = DexNetworkSession();
      addTearDown(ui.dispose);
      sessions = ParallelMarketOperations(
        first,
        second,
        LocalConfig(
          https: false,
          port: 17994,
          rpcPassword: 'synthetic-secondary',
        ),
        removeStartupFile: () async {},
        reviewedManualOrder: ui.reviewedHere,
      );
      when(
        () => second.kdfMain(any(), logLevel: any(named: 'logLevel')),
      ).thenThrow(StateError('synthetic offline engine'));
      await sessions.kdfMain({...login, 'enable_hd': true});
      final cancel = {'method': 'cancel_order', 'uuid': 'synthetic-order'};
      await expectLater(sessions.mm2Rpc(cancel), throwsStateError);
      await expectLater(
        sessions.select(DexNetwork.gleec),
        throwsA(isA<SecondaryMarketUnavailable>()),
      );
      final result = await ui.submitReviewed(
        ui.generation,
        () => sessions.mm2Rpc(cancel),
        method: 'cancel_order',
      );
      expect(result['engine'], 'first');
      verifyNever(() => second.mm2Rpc(any()));
    },
  );

  test(
    'DOC trial restricts orders and bot to the selected test market',
    () async {
      final ui = DexNetworkSession();
      addTearDown(ui.dispose);
      sessions = ParallelMarketOperations(
        first,
        second,
        LocalConfig(https: false, port: 17994, rpcPassword: 'fixture'),
        removeStartupFile: () async {},
        reviewedManualOrder: ui.reviewedHere,
        testMarket: true,
      );
      ui.transition = sessions.select;
      final catalogue = [
        for (final name in ['DOC', 'MARTY', 'LCC', 'LTC'])
          {
            'coin': name,
            'protocol': {'type': 'UTXO'},
            'derivation_path': "m/44'/141'",
            'is_testnet': name == 'DOC' || name == 'MARTY',
          },
      ];
      await sessions.kdfMain({...login, 'enable_hd': true, 'coins': catalogue});
      for (final engine in [first, second]) {
        when(() => engine.mm2Rpc(any())).thenAnswer(
          (_) async => {
            'result': 'ok',
            'engine': engine == first ? 'first' : 'second',
          },
        );
      }
      Future<Map<String, dynamic>> send(Map<String, dynamic> request) =>
          ui.submitReviewed(
            ui.generation,
            () => sessions.mm2Rpc(request),
            method: request['method'] as String,
          );
      const order = {'method': 'setprice', 'base': 'DOC', 'rel': 'MARTY'};
      const start = {
        'method': 'start_simple_market_maker_bot',
        'params': {
          'cfg': {
            'DOC/MARTY': {'enable': true, 'base': 'DOC', 'rel': 'MARTY'},
          },
        },
      };
      const stop = {'method': 'stop_simple_market_maker_bot'};
      for (final n in DexNetwork.values) {
        await ui.select(n);
        final destination = n == DexNetwork.komodo ? 'first' : 'second';
        await expectLater(
          send({...order, 'base': 'LCC', 'rel': 'LTC'}),
          throwsStateError,
        );
        await expectLater(
          send({
            ...start,
            'params': {
              'cfg': {
                'real': {'enable': true, 'base': 'LCC', 'rel': 'LTC'},
              },
            },
          }),
          throwsStateError,
        );
        await expectLater(sessions.mm2Rpc(start), throwsStateError);
        expect((await send(order))['engine'], destination);
        expect(
          (await send({...order, 'method': 'sell'}))['engine'],
          destination,
        );
        expect((await send(start))['engine'], destination);
        await expectLater(send(order), throwsStateError);
        await expectLater(
          sessions.select(
            n == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
          ),
          throwsStateError,
        );
        expect((await send(stop))['engine'], destination);
        expect(
          (await send({'method': 'cancel_order', 'uuid': 'test'}))['engine'],
          destination,
        );
      }
      await sessions.kdfStop();
      catalogue.first['is_testnet'] = false;
      await sessions.kdfMain({...login, 'enable_hd': true, 'coins': catalogue});
      await expectLater(send(order), throwsStateError);
      await expectLater(send(start), throwsStateError);
    },
  );
  test('manual HD order reaches only the reviewed engine and method', () async {
    final ui = DexNetworkSession();
    sessions = ParallelMarketOperations(
      first,
      second,
      LocalConfig(
        https: false,
        port: 17994,
        rpcPassword: 'synthetic-secondary',
      ),
      removeStartupFile: () async {},
      reviewedManualOrder: ui.reviewedHere,
    );
    ui.transition = sessions.select;
    await sessions.kdfMain({
      ...login,
      'enable_hd': true,
      'coins': [
        for (final ticker in [
          'DASH',
          'DGB',
          'BTC',
          'LCC',
          'LCC-segwit',
          'LTC',
          'LTC-segwit',
          'ETH',
          'VIEW',
        ])
          {
            'coin': ticker,
            'protocol': {'type': ticker == 'ETH' ? 'ETH' : 'UTXO'},
            'derivation_path': "m/44'/0'",
            'wallet_only': ticker == 'VIEW',
          },
        {
          'coin': 'TOKEN',
          'protocol': {
            'type': 'ERC20',
            'protocol_data': {'platform': 'ETH'},
          },
        },
      ],
    });
    for (final net in [DexNetwork.komodo, DexNetwork.gleec]) {
      await ui.select(net);
      final req = {'method': 'setprice', 'base': 'LCC', 'rel': 'LTC'};
      await expectLater(sessions.mm2Rpc(req), throwsStateError);
      await expectLater(
        sessions.mm2Rpc({
          'method': 'start_simple_market_maker_bot',
          'params': {
            'cfg': {
              'LCC/LTC': {
                'base': 'LCC',
                'rel': 'LTC',
                'enable': true,
                'spread': '1.03',
                'price_elapsed_validity': 300,
              },
            },
          },
        }),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'reason',
            contains('reviewed manual order'),
          ),
        ),
      );
      await expectLater(
        ui.submitReviewed(
          ui.generation,
          () => sessions.mm2Rpc(req),
          method: 'sell',
        ),
        throwsStateError,
      );
      await expectLater(
        ui.submitReviewed(
          ui.generation,
          () => sessions.mm2Rpc({...req, 'rel': 'VIEW'}),
          method: 'setprice',
        ),
        throwsStateError,
      );
      for (final tokenPair in [('TOKEN', 'ETH'), ('ETH', 'TOKEN')]) {
        for (final method in ['setprice', 'sell']) {
          final submission = ui.submitReviewed(
            ui.generation,
            () => sessions.mm2Rpc({
              'method': method,
              'base': tokenPair.$1,
              'rel': tokenPair.$2,
            }),
            method: method,
          );
          if (patchedBuild) {
            final result = await submission;
            expect(
              result['engine'],
              net == DexNetwork.komodo ? 'first' : 'second',
            );
          } else {
            await expectLater(
              submission,
              throwsA(
                isA<StateError>().having(
                  (e) => e.message,
                  'reason',
                  contains('EVM token'),
                ),
              ),
            );
          }
        }
      }
      final quote = await sessions.mm2Rpc({
        'method': 'trade_preimage',
        'base': 'ETH',
        'rel': 'TOKEN',
      });
      expect(quote['engine'], net == DexNetwork.komodo ? 'first' : 'second');
      for (final lcc in ['LCC', 'LCC-segwit']) {
        for (final pair in [
          (lcc, 'LTC'),
          ('LTC', lcc),
          (lcc, 'LTC-segwit'),
          ('LTC-segwit', lcc),
          ('DASH', lcc),
          (lcc, 'DASH'),
          ('DGB', lcc),
          (lcc, 'DGB'),
          ('DGB', 'BTC'),
        ]) {
          for (final method in ['setprice', 'sell', 'trade_preimage']) {
            final result = await ui.submitReviewed(
              ui.generation,
              () => sessions.mm2Rpc({
                'method': method,
                'base': pair.$1,
                'rel': pair.$2,
              }),
              method: method,
            );
            expect(
              result['engine'],
              net == DexNetwork.komodo ? 'first' : 'second',
            );
          }
        }
      }
      await expectLater(
        ui.submitReviewed(
          ui.generation,
          () => sessions.mm2Rpc({
            'method': 'setprice',
            'base': 'DASH',
            'rel': 'DASH',
          }),
          method: 'setprice',
        ),
        throwsStateError,
      );
      for (final method in ['setprice', 'sell', 'cancel_order']) {
        final result = await ui.submitReviewed(
          ui.generation,
          () => sessions.mm2Rpc({...req, 'method': method}),
          method: method,
        );
        expect(result['engine'], net == DexNetwork.komodo ? 'first' : 'second');
      }
    }
    await sessions.kdfStop();
    await expectLater(
      ui.submitReviewed(
        ui.generation,
        () => sessions.mm2Rpc({'method': 'sell', 'base': 'LCC', 'rel': 'LTC'}),
        method: 'sell',
      ),
      throwsStateError,
    );
    ui.dispose();
  });
  test(
    'catalogue HD UTXO and Ethereum platforms prepare both external addresses',
    () async {
      await sessions.kdfMain({
        ...login,
        'enable_hd': true,
        'coins': [
          for (final ticker in ['BTC', 'DGB', 'ETH'])
            {
              'coin': ticker,
              'protocol': {'type': ticker == 'ETH' ? 'ETH' : 'UTXO'},
              'derivation_path': "m/44'/0'",
            },
        ],
      });
      for (final (method, ticker) in [
        ('electrum', 'BTC'),
        ('electrum', 'DGB'),
        ('enable_eth_with_tokens', 'ETH'),
        ('task::enable_eth::init', 'ETH'),
      ]) {
        final legacy = method == 'electrum';
        await sessions.mm2Rpc({
          'method': method,
          if (legacy)
            'coin': ticker
          else
            'params': <String, dynamic>{
              'ticker': ticker,
              'erc20_tokens_requests': [],
            },
        });
        for (final (engine, index) in [(first, 0), (second, 1)]) {
          final sent =
              verify(() => engine.mm2Rpc(captureAny())).captured.single as Map;
          final params = legacy ? sent : sent['params'] as Map;
          expect(params['path_to_address']['address_id'], index);
          expect(params['min_addresses_number'], 2);
          if (!legacy) expect(params['erc20_tokens_requests'], isEmpty);
        }
      }
    },
  );
  test(
    'one login starts both; selecting either market never stops or restarts an engine',
    () async {
      await sessions.kdfMain(login);
      verify(() => first.kdfMain(login, logLevel: null)).called(1);
      final secondParams =
          verify(
                () => second.kdfMain(captureAny(), logLevel: null),
              ).captured.single
              as Map;
      expect(secondParams['rpcport'], 17994);
      expect(secondParams['wallet_name'], 'synthetic');
      for (final network in [
        DexNetwork.gleec,
        DexNetwork.komodo,
        DexNetwork.gleec,
      ]) {
        await sessions.select(network);
        for (final method in [
          'orderbook',
          'best_orders',
          'my_orders',
          'my_recent_swaps',
          'trade_preimage',
        ]) {
          expect(
            (await sessions.mm2Rpc({'method': method}))['engine'],
            network == DexNetwork.gleec ? 'second' : 'first',
          );
        }
        expect(
          (await sessions.mm2Rpc({'method': 'my_balance'}))['engine'],
          'first',
        );
      }
      verifyNever(() => first.kdfStop());
      verifyNever(() => second.kdfStop());
      await sessions.kdfStop();
      verify(() => first.kdfStop()).called(1);
      verify(() => second.kdfStop()).called(1);
    },
  );
  test(
    'a late history response cannot populate the newly selected network',
    () async {
      await sessions.kdfMain(login);
      final pending = Completer<Map<String, dynamic>>();
      when(() => first.mm2Rpc(any())).thenAnswer((_) => pending.future);
      final history = sessions.mm2Rpc({'method': 'my_recent_swaps'});
      await sessions.select(DexNetwork.gleec);
      pending.complete({
        'result': ['old'],
      });
      await expectLater(history, throwsStateError);
    },
  );
  group('HD registration and dual login', () {
    const registration = {
      'wallet_name': 'synthetic',
      'wallet_password': 'fixture-only',
      'rpc_password': 'synthetic-primary',
      'enable_hd': true,
      'allow_registrations': true,
      'rpc_local_only': true,
      'coins': [
        {
          'coin': 'DOC',
          'protocol': {'type': 'UTXO'},
          'derivation_path': "m/44'/141'",
          'is_testnet': true,
        },
        {
          'coin': 'MARTY',
          'protocol': {'type': 'UTXO'},
          'derivation_path': "m/44'/141'",
          'is_testnet': true,
        },
      ],
    };

    void respond(
      _Engine engine, {
      String hash = 'same-fixture',
      bool persisted = true,
    }) {
      when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
        final req = inv.positionalArguments.single as Map;
        switch (req['method']) {
          case 'get_wallet_names':
            return {
              'result': {
                'wallet_names': [if (persisted) 'synthetic'],
                'activated_wallet': 'synthetic',
              },
            };
          case 'get_public_key_hash':
            return {
              'result': {'public_key_hash': hash},
            };
          default:
            return {'engine': engine == first ? 'first' : 'second'};
        }
      });
    }

    for (final restoring in [false, true]) {
      test(
        'only the persisted HD login reaches GLEEC (restore: $restoring)',
        () async {
          final ui = DexNetworkSession();
          addTearDown(ui.dispose);
          var removed = false;
          sessions = ParallelMarketOperations(
            first,
            second,
            LocalConfig(
              https: false,
              port: 17994,
              rpcPassword: 'synthetic-secondary',
            ),
            removeStartupFile: () async {
              removed = true;
            },
            reviewedManualOrder: ui.reviewedHere,
            testMarket: true,
          );
          ui.transition = sessions.select;
          respond(first);
          respond(second);
          final params = {
            ...registration,
            if (restoring) 'passphrase': 'fixture-marker',
            'unknown': 'private',
          };
          expect(await sessions.kdfMain(params), KdfStartupResult.ok);
          expect(removed, isTrue);
          final loginParams =
              verify(
                    () => second.kdfMain(captureAny(), logLevel: null),
                  ).captured.single
                  as Map;
          expect(loginParams['wallet_name'], 'synthetic');
          expect(loginParams['allow_registrations'], isFalse);
          expect(loginParams['enable_hd'], isTrue);
          expect(loginParams['rpcport'], 17994);
          expect(loginParams['rpc_password'], 'synthetic-secondary');
          expect(loginParams['rpc_local_only'], isTrue);
          expect(loginParams.containsKey('passphrase'), isFalse);
          expect(loginParams.containsKey('unknown'), isFalse);
          expect(params.containsKey('passphrase'), restoring);
          expect(params['allow_registrations'], isTrue);
          for (final network in [DexNetwork.komodo, DexNetwork.gleec]) {
            await ui.select(network);
            final order = await ui.submitReviewed(
              ui.generation,
              () => sessions.mm2Rpc({
                'method': 'setprice',
                'base': 'DOC',
                'rel': 'MARTY',
              }),
              method: 'setprice',
            );
            expect(
              order['engine'],
              network == DexNetwork.komodo ? 'first' : 'second',
            );
          }
        },
      );
    }
    test('a different account hash disables only the secondary', () async {
      respond(first);
      respond(second, hash: 'another-fixture');
      expect(await sessions.kdfMain(registration), KdfStartupResult.ok);
      await expectLater(
        sessions.select(DexNetwork.gleec),
        throwsA(isA<SecondaryMarketUnavailable>()),
      );
      verify(() => second.kdfStop()).called(1);
      verifyNever(() => first.kdfStop());
      expect(
        (await sessions.mm2Rpc({'method': 'orderbook'}))['engine'],
        'first',
      );
    });
    test(
      'incomplete registration and unnamed restoration never start another engine',
      () async {
        respond(first, persisted: false);
        expect(await sessions.kdfMain(registration), KdfStartupResult.ok);
        expect(
          await sessions.kdfMain({'passphrase': 'fixture-only'}),
          KdfStartupResult.ok,
        );
        verifyNever(() => second.kdfMain(any(), logLevel: null));
      },
    );
  });
  test('failed secondary startup keeps primary usable', () async {
    when(
      () => second.kdfMain(any(), logLevel: any(named: 'logLevel')),
    ).thenAnswer((_) async => KdfStartupResult.spawnError);
    expect(await sessions.kdfMain(login), KdfStartupResult.ok);
    await expectLater(
      sessions.select(DexNetwork.gleec),
      throwsA(isA<SecondaryMarketUnavailable>()),
    );
    expect((await sessions.mm2Rpc({'method': 'orderbook'}))['engine'], 'first');
  });
  test(
    'fixture holds two outstanding orders and independent swap histories during market changes',
    () async {
      await sessions.kdfMain(login);
      for (final (engine, id) in [
        (first, 'synthetic-8762'),
        (second, 'synthetic-6133'),
      ]) {
        when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
          final req = inv.positionalArguments.single as Map;
          return {
            'result': req['method'] == 'my_orders'
                ? ['open-$id']
                : ['filled-$id'],
          };
        });
      }
      for (final net in [
        DexNetwork.komodo,
        DexNetwork.gleec,
        DexNetwork.komodo,
      ]) {
        await sessions.select(net);
        expect((await sessions.mm2Rpc({'method': 'my_orders'}))['result'], [
          'open-synthetic-${net.netId}',
        ]);
        expect(
          (await sessions.mm2Rpc({'method': 'my_recent_swaps'}))['result'],
          ['filled-synthetic-${net.netId}'],
        );
        for (final method in ['setprice', 'buy', 'sell', 'cancel_order']) {
          await expectLater(
            sessions.mm2Rpc({'method': method}),
            throwsStateError,
          );
        }
      }
    },
  );
  test(
    'two mock trades use the same wallet, with fees, and fill independently',
    () async {
      await sessions.kdfMain(login);
      final wallet = _SimulatedWallet();
      for (final (network, engine) in [
        (DexNetwork.komodo, first),
        (DexNetwork.gleec, second),
      ]) {
        when(() => engine.mm2Rpc(any())).thenAnswer((call) async {
          final request = call.positionalArguments.single as Map;
          return {
            'result': request['method'] == 'my_orders'
                ? [...?wallet.open[network]?.keys]
                : [...?wallet.fills[network]],
          };
        });
      }
      wallet.place(DexNetwork.komodo, 'A', 3000, 1);
      expect(
        () => wallet.place(DexNetwork.gleec, 'B', 1992, 1),
        throwsStateError,
      );
      wallet.place(DexNetwork.gleec, 'B', 1991, 1);
      expect(wallet.available, 0);
      await sessions.select(DexNetwork.gleec);
      expect((await sessions.mm2Rpc({'method': 'my_orders'}))['result'], ['B']);
      wallet.fill(DexNetwork.komodo, 'A');
      expect(
        (await sessions.mm2Rpc({'method': 'my_recent_swaps'}))['result'],
        isEmpty,
      );
      wallet.fill(DexNetwork.gleec, 'B');
      expect((await sessions.mm2Rpc({'method': 'my_recent_swaps'}))['result'], [
        'B',
      ]);
      await sessions.select(DexNetwork.komodo);
      expect((await sessions.mm2Rpc({'method': 'my_recent_swaps'}))['result'], [
        'A',
      ]);
    },
  );
  test(
    'manual submissions target the selected engine but validation sends none',
    () async {
      await sessions.kdfMain(login);
      for (final network in [DexNetwork.gleec, DexNetwork.komodo]) {
        await sessions.select(network);
        for (final method in ['setprice', 'buy', 'sell', 'cancel_order']) {
          expect(sessions.destinationFor(method), network);
          await expectLater(
            sessions.mm2Rpc({'method': method}),
            throwsStateError,
          );
        }
        expect(sessions.destinationFor('my_balance'), DexNetwork.komodo);
      }
      verifyNever(() => first.mm2Rpc(any()));
      verifyNever(() => second.mm2Rpc(any()));
    },
  );
  for (final legacy in [false, true]) {
    test(
      'HD activation uses address 0 and 1 without mutating the request (legacy=$legacy)',
      () async {
        await sessions.kdfMain({...login, 'enable_hd': true});
        for (final ticker in [
          'LCC',
          'LCC-segwit',
          'VAL',
          'LTC',
          'LTC-segwit',
        ]) {
          final original = <String, dynamic>{'min_addresses_number': 5};
          final request = legacy
              ? <String, dynamic>{
                  'method': 'electrum',
                  'coin': ticker,
                  ...original,
                }
              : <String, dynamic>{
                  'method': 'task::enable_utxo::init',
                  'params': <String, dynamic>{
                    'ticker': ticker,
                    'activation_params': original,
                  },
                };
          await sessions.mm2Rpc(request);
          for (final (engine, index) in [(first, 0), (second, 1)]) {
            final sent =
                verify(() => engine.mm2Rpc(captureAny())).captured.single
                    as Map;
            final activation = legacy
                ? sent
                : sent['params']['activation_params'] as Map;
            expect(activation['path_to_address'], {
              'account_id': 0,
              'chain': 'External',
              'address_id': index,
            });
            expect(activation['min_addresses_number'], 5);
          }
          expect(original.containsKey('path_to_address'), isFalse);
          expect(request.containsKey('path_to_address'), isFalse);
        }
      },
    );
  }
  test(
    'second HD address is derived even if caller requested only one',
    () async {
      await sessions.kdfMain({...login, 'enable_hd': true});
      await sessions.mm2Rpc({
        'method': 'electrum',
        'coin': 'LCC',
        'min_addresses_number': 1,
      });
      final firstActivation =
          verify(() => first.mm2Rpc(captureAny())).captured.single as Map;
      expect(firstActivation['min_addresses_number'], 2);
      expect(firstActivation['path_to_address']['address_id'], 0);
      expect(
        (verify(() => second.mm2Rpc(captureAny())).captured.single
            as Map)['min_addresses_number'],
        2,
      );
    },
  );
  test(
    'a subsequent non-HD session does not inherit HD address routing',
    () async {
      await sessions.kdfMain({...login, 'enable_hd': true});
      await sessions.kdfStop();
      await sessions.kdfMain({...login, 'enable_hd': false});
      await sessions.mm2Rpc({'method': 'electrum', 'coin': 'LCC'});
      final sent =
          verify(() => second.mm2Rpc(captureAny())).captured.single as Map;
      expect(sent.containsKey('path_to_address'), isFalse);
    },
  );
}
