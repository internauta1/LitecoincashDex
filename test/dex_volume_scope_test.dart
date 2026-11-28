import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/mm2/mm2.dart';
import 'package:web_dex/mm2/mm2_api/mm2_api.dart';
import 'package:web_dex/mm2/mm2_api/rpc/max_maker_vol/max_maker_vol_req.dart';
import 'package:web_dex/mm2/mm2_api/rpc/max_taker_vol/max_taker_vol_request.dart';

class _Engine extends Mock implements Mm2RpcClient {}

class _Wallet extends Mock implements KomodoDefiSdk {}

void main() {
  test(
    'failed market limits never substitute the aggregate wallet balance',
    () async {
      final engine = _Engine();
      final wallet = _Wallet();
      final api = Mm2Api(mm2: engine, sdk: wallet);
      final maker = MaxMakerVolRequest(coin: 'LCC-segwit');
      final taker = MaxTakerVolRequest(coin: 'LCC-segwit');
      when(
        () => engine.call(maker),
      ).thenAnswer((_) async => {'error': 'unavailable'});
      when(
        () => engine.call(taker),
      ).thenAnswer((_) async => {'error': 'unavailable'});
      expect(await api.getMaxMakerVolume(maker), isNull);
      expect(await api.getMaxTakerVolume(taker), isNull);
      verifyNever(() => wallet.assets);
      verifyNever(() => wallet.pubkeys);
    },
  );
}
