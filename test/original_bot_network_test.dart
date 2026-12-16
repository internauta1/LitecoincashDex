import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';
import 'package:web_dex/services/dex_network/native_bot_guard.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/market_maker_bot_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/market_maker_bot_parameters.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/trade_coin_pair_config.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/trade_volume.dart';

class _Engine extends Mock implements IKdfOperations {}

const start = 'start_simple_market_maker_bot';
const stop = 'stop_simple_market_maker_bot';
const ok = {
  'result': {'result': 'Success'},
};
const manual = {'method': 'setprice', 'base': 'LTC', 'rel': 'LCC'};
const stopped = {'error_type': 'AlreadyStopped', 'error': 'stopped'};
Map<String, dynamic> book({Map? maker, Map? taker}) => {
  'result': {
    'maker_orders': {if (maker != null) 'm': maker},
    'taker_orders': {
      if (taker != null) 't': {'request': taker},
    },
  },
};
Map<String, dynamic> launch() {
  final cfg = TradeCoinPairConfig(
    name: 'LCC-SEGWIT/LTC',
    baseCoinId: 'LCC-segwit',
    relCoinId: 'LTC',
    spread: '1.03',
    minVolume: TradeVolume.percentage(.1),
    maxVolume: TradeVolume.percentage(.9),
  );
  return MarketMakerBotRequest(
    id: 1,
    userpass: 'fixture1',
    params: MarketMakerBotParameters(
      botRefreshRate: 60,
      tradeCoinPairs: {cfg.name: cfg},
    ),
  ).toJson();
}

void main() {
  for (final net in DexNetwork.values) {
    group('Original bot on $net', () {
      late DexNetworkSession ui;
      late ParallelMarketOperations operations;
      late List<String> sent;
      late Future<Map<String, dynamic>> Function(Map<String, dynamic>) answer;
      Future<Map<String, dynamic>> submit(Map<String, dynamic> req) =>
          ui.submitReviewed(
            ui.generation,
            () => operations.mm2Rpc(req),
            method: req['method'] as String,
          );
      setUp(() async {
        ui = DexNetworkSession();
        addTearDown(ui.dispose);
        final a = _Engine(), b = _Engine();
        sent = [];
        answer = (req) async => req['method'] == 'my_orders' ? book() : ok;
        for (final engine in [a, b]) {
          when(() => engine.isRunning()).thenAnswer((_) async => false);
          when(
            () => engine.kdfMain(any(), logLevel: any(named: 'logLevel')),
          ).thenAnswer((_) async => KdfStartupResult.ok);
          when(() => engine.kdfStop()).thenAnswer((_) async => StopStatus.ok);
          when(() => engine.mm2Rpc(any())).thenAnswer((inv) async {
            final req = inv.positionalArguments.first as Map<String, dynamic>;
            expect(engine, same(net == DexNetwork.komodo ? a : b));
            if (req['method'] == start || req['method'] == 'my_orders') {
              expect(
                req['userpass'],
                net == DexNetwork.komodo ? 'fixture1' : 'fixture2',
              );
            }
            sent.add(req['method'] as String);
            return answer(req);
          });
        }
        operations = ParallelMarketOperations(
          a,
          b,
          LocalConfig(https: false, port: 17994, rpcPassword: 'fixture2'),
          removeStartupFile: () async {},
          reviewedManualOrder: ui.reviewedHere,
          nativeBot: true,
        );
        ui.parallel = true;
        ui.transition = operations.select;
        await operations.kdfMain({
          'wallet_name': 'fixture',
          'enable_hd': true,
          'allow_registrations': false,
          'coins': [
            for (final name in ['LCC', 'LCC-segwit', 'LTC', 'BTC'])
              {
                'coin': name,
                'protocol': {'type': 'UTXO'},
                'derivation_path': "m/44'/141'",
              },
          ],
        });
        await ui.select(net);
      });
      test(
        'maker, reversed taker and unreadable orders all block start without a cancellation',
        () async {
          for (final response in [
            book(maker: {'base': 'LCC-segwit', 'rel': 'LTC'}),
            book(taker: {'base': 'LTC-segwit', 'rel': 'LCC'}),
            book(maker: {}),
            {'error': 'offline'},
            {
              'result': {'maker_orders': {}},
            },
          ]) {
            answer = (_) async => response;
            await expectLater(submit(launch()), throwsA(isA<BotCheckFailed>()));
            expect(operations.botReserved, isFalse);
          }
          expect(sent, List.filled(5, 'my_orders'));
        },
      );
      test(
        'selected network and original RPC, matching manual only blocked until confirmed stop',
        () async {
          answer = (req) async {
            if (req['method'] == 'my_orders')
              return book(maker: {'base': 'BTC', 'rel': 'LCC'});
            if (req['method'] == start) {
              expect(req['params']['cfg'].keys, ['LCC-segwit/LTC']);
              expect(req['params']['cfg']['LCC-segwit/LTC']['spread'], '1.03');
            }
            if (req['method'] == stop) return stopped;
            return ok;
          };
          await expectLater(operations.mm2Rpc(launch()), throwsStateError);
          await submit(launch());
          expect(operations.botReserved, isTrue);
          await expectLater(submit(manual), throwsA(isA<BotCheckFailed>()));
          await expectLater(
            ui.select(
              net == DexNetwork.komodo ? DexNetwork.gleec : DexNetwork.komodo,
            ),
            throwsStateError,
          );
          await submit({...manual, 'rel': 'BTC'});
          await submit({'method': stop, 'mmrpc': '2.0'});
          expect(operations.botReserved, isFalse);
          await submit(manual);
          expect(sent, ['my_orders', start, 'setprice', stop, 'setprice']);
        },
      );
      test(
        'a manual submission cannot race the order check in either direction',
        () async {
          final wait = Completer<Map<String, dynamic>>();
          answer = (_) => wait.future;
          final order = submit(manual);
          await expectLater(submit(launch()), throwsA(isA<BotCheckFailed>()));
          wait.complete(ok);
          await order;
          final check = Completer<Map<String, dynamic>>();
          answer = (_) => check.future;
          final starting = submit(launch());
          await expectLater(submit(manual), throwsA(isA<BotCheckFailed>()));
          await operations.kdfStop();
          check.complete(book());
          await expectLater(starting, throwsA(isA<BotCheckFailed>()));
          expect(sent, ['setprice', 'my_orders']);
        },
      );
      test(
        'uncertain start never retried, reservation survives unconfirmed stop',
        () async {
          answer = (req) async => req['method'] == 'my_orders'
              ? book()
              : throw TimeoutException('test');
          await expectLater(submit(launch()), throwsA(isA<TimeoutException>()));
          await expectLater(submit(launch()), throwsA(isA<BotCheckFailed>()));
          await expectLater(
            submit({'method': stop}),
            throwsA(isA<TimeoutException>()),
          );
          expect(sent, ['my_orders', start, stop]);
          expect(operations.botReserved, isTrue);
        },
      );
      test(
        'stopping retains pair protection until engine cleanup finishes',
        () async {
          final guard = NativeBotGuard(pollDelay: Duration.zero);
          await guard.start(
            launch(),
            (r) async => r['method'] == 'my_orders' ? book() : ok,
            () => true,
          );
          var count = 0;
          await guard.stop({'method': stop}, (r) async {
            expect(guard.active, isTrue);
            await expectLater(
              guard.manual(manual, (_) async => ok),
              throwsA(isA<BotCheckFailed>()),
            );
            return [
              ok,
              {'error_type': 'AlreadyStopping'},
              stopped,
            ][count++];
          }, () => true);
          expect(count, 3);
          expect(guard.active, isFalse);
        },
      );
    });
  }
}
