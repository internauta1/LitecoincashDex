import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:web_dex/services/dex_network/network_operations.dart';
import 'package:web_dex/services/dex_network/network_session.dart';

class _Backend extends Mock implements IKdfOperations {}

void main() {
  late _Backend komodo, gleec;
  late NetworkOperations router;
  final config = {
    'coins': [
      for (final ticker in ['LTC', 'LCC'])
        {
          'coin': ticker,
          'protocol': {'type': 'UTXO'},
        },
    ],
  };
  const pair = {'base': 'LTC', 'rel': 'LCC'};
  setUp(() {
    komodo = _Backend();
    gleec = _Backend();
    for (final backend in [komodo, gleec]) {
      when(() => backend.kdfStop()).thenAnswer((_) async => StopStatus.ok);
      when(() => backend.isRunning()).thenAnswer((_) async => false);
      when(
        () => backend.mm2Rpc(any()),
      ).thenAnswer((_) async => {'result': 'ok'});
      when(
        () => backend.kdfMain(any(), logLevel: any(named: 'logLevel')),
      ).thenAnswer((_) async => KdfStartupResult.ok);
      when(() => backend.dispose()).thenReturn(null);
    }
    router = NetworkOperations({
      DexNetwork.komodo: komodo,
      DexNetwork.gleec: gleec,
    });
  });
  test(
    '8762 is default; financial methods go only to the active backend',
    () async {
      await router.kdfMain(config);
      await router.mm2Rpc({'method': 'setprice', ...pair});
      verify(() => komodo.mm2Rpc({'method': 'setprice', ...pair})).called(1);
      verifyNever(() => gleec.mm2Rpc(any()));
      await router.select(DexNetwork.gleec, signedIn: () async => false);
      await router.kdfMain(config);
      for (final method in [
        'trade_preimage',
        'enable',
        'setprice',
        'sell',
        'buy',
      ]) {
        await router.mm2Rpc({'method': method, ...pair});
        verify(() => gleec.mm2Rpc({'method': method, ...pair})).called(1);
      }
    },
  );
  test(
    '6133 copied wallet management cannot change the encrypted copy',
    () async {
      await router.select(DexNetwork.gleec, signedIn: () async => false);
      await router.kdfMain(config);
      for (final method in ['delete_wallet', 'change_mnemonic_password']) {
        await expectLater(
          router.mm2Rpc({'method': method, ...pair}),
          throwsStateError,
        );
      }
      verifyNever(() => gleec.mm2Rpc(any()));
    },
  );
  test('authenticated session refuses network switching', () async {
    await expectLater(
      router.select(DexNetwork.gleec, signedIn: () async => true),
      throwsStateError,
    );
    expect(router.network, DexNetwork.komodo);
    verifyNever(() => komodo.kdfStop());
  });
  test('in-flight submission blocks switch before any shutdown', () async {
    final pending = Completer<Map<String, dynamic>>();
    when(() => komodo.mm2Rpc(any())).thenAnswer((_) => pending.future);
    await router.kdfMain(config);
    final request = router.mm2Rpc({'method': 'setprice', ...pair});
    await expectLater(
      router.select(DexNetwork.gleec, signedIn: () async => false),
      throwsStateError,
    );
    verifyNever(() => komodo.kdfStop());
    pending.complete({'result': 'order'});
    await request;
  });
  test('read response from old generation is discarded', () async {
    final pending = Completer<Map<String, dynamic>>();
    when(() => komodo.mm2Rpc(any())).thenAnswer((_) => pending.future);
    final request = router.mm2Rpc({'method': 'trade_preimage'});
    final rejected = expectLater(request, throwsStateError);
    await router.select(DexNetwork.gleec, signedIn: () async => false);
    pending.complete({'result': 'old-fees'});
    await rejected;
    verifyNever(() => gleec.mm2Rpc(any()));
  });
  test('unconfirmed shutdown does not activate the other engine', () async {
    when(
      () => komodo.kdfStop(),
    ).thenAnswer((_) async => StopStatus.errorStopping);
    await expectLater(
      router.select(DexNetwork.gleec, signedIn: () async => false),
      throwsStateError,
    );
    expect(router.network, DexNetwork.komodo);
    verifyNever(() => gleec.kdfMain(any(), logLevel: any(named: 'logLevel')));
  });
  test(
    'running old engine is not accepted even after stop acknowledgement',
    () async {
      when(() => komodo.isRunning()).thenAnswer((_) async => true);
      await expectLater(
        router.select(DexNetwork.gleec, signedIn: () async => false),
        throwsStateError,
      );
      expect(router.network, DexNetwork.komodo);
    },
  );
  test('transition rejects new requests and concurrent transitions', () async {
    final auth = Completer<bool>();
    final change = router.select(DexNetwork.gleec, signedIn: () => auth.future);
    await expectLater(router.mm2Rpc({'method': 'buy'}), throwsStateError);
    await expectLater(
      router.select(DexNetwork.gleec, signedIn: () async => false),
      throwsStateError,
    );
    auth.complete(false);
    await change;
  });
  test('cannot switch while login startup is pending', () async {
    final pending = Completer<KdfStartupResult>();
    when(
      () => komodo.kdfMain(any(), logLevel: any(named: 'logLevel')),
    ).thenAnswer((_) => pending.future);
    final start = router.kdfMain({'wallet_name': 'synthetic'});
    await expectLater(
      router.select(DexNetwork.gleec, signedIn: () async => false),
      throwsStateError,
    );
    pending.complete(KdfStartupResult.ok);
    await start;
  });
  test('selected network handles login and logout on same backend', () async {
    await router.select(DexNetwork.gleec, signedIn: () async => false);
    await router.kdfMain({'wallet_name': 'synthetic'});
    verify(
      () => gleec.kdfMain({'wallet_name': 'synthetic'}, logLevel: null),
    ).called(1);
    await router.kdfStop();
    verify(() => gleec.kdfStop()).called(1);
  });
  test('6133 cannot reuse the 8762 bot settings', () async {
    await router.select(DexNetwork.gleec, signedIn: () async => false);
    await expectLater(
      router.mm2Rpc({'method': 'start_simple_market_maker_bot'}),
      throwsStateError,
    );
    verifyNever(() => gleec.mm2Rpc(any()));
  });
  test('disposed router rejects requests', () async {
    router.dispose();
    await expectLater(router.mm2Rpc({'method': 'sell'}), throwsStateError);
  });
  test(
    'warmup failure does not mislabel selected network as previous network',
    () async {
      final session = DexNetworkSession();
      session.transition = (_) async {};
      session.warmup = () async => throw StateError('unavailable');
      await expectLater(session.select(DexNetwork.gleec), throwsStateError);
      expect(session.network, DexNetwork.gleec);
      expect(session.generation, 1);
      expect(session.ready, false);
      session.warmup = () async {};
      await session.select(DexNetwork.gleec);
      expect(session.ready, true);
      expect(session.switching, false);
      session.dispose();
    },
  );
}
