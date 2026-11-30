import 'dart:convert';
import 'dart:io';
import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart'
    show EthWithTokensActivationParams;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:web_dex/services/dex_network/network_operations.dart';
import 'package:web_dex/services/dex_network/parallel_market_operations.dart';

class _Engine extends Mock implements IKdfOperations {}

void main() {
  for (final (token, platform) in [
    ('USDC-PLG20', 'POL'),
    ('USDT-PLG20', 'POL'),
    ('USDC-ERC20', 'ETH'),
    ('USDC-BEP20', 'BNB'),
  ]) {
    test('6133 recovers $token quotes only with $platform active', () async {
      final first = _Engine(), second = _Engine();
      for (final engine in [first, second]) {
        when(
          () => engine.kdfMain(any(), logLevel: any(named: 'logLevel')),
        ).thenAnswer((_) async => KdfStartupResult.ok);
        when(() => engine.isRunning()).thenAnswer((_) async => false);
      }
      final sessions = ParallelMarketOperations(
        first,
        second,
        LocalConfig(
          https: false,
          port: 17994,
          rpcPassword: 'synthetic-secondary',
        ),
        platformParams: (ticker) async {
          final catalogue = jsonDecode(
            await File(
              'sdk/packages/komodo_defi_framework/assets/config/coins_config.json',
            ).readAsString(),
          );
          return EthWithTokensActivationParams.fromJson(
            catalogue[ticker],
          ).toRpcParams();
        },
        removeStartupFile: () async {},
      );
      await sessions.kdfMain({
        'enable_hd': true,
        'allow_registrations': false,
        'wallet_name': 'synthetic',
        'coins': [
          {
            'coin': platform,
            'protocol': {'type': 'ETH'},
            'derivation_path': "m/44'/60'",
          },
          {
            'coin': token,
            'protocol': {
              'type': 'ERC20',
              'protocol_data': {'platform': platform},
            },
          },
        ],
      });
      await sessions.select(DexNetwork.gleec);
      var allowPlatform = false,
          platformReady = false,
          tokenReady = false,
          refuse = false,
          activations = 0;
      when(() => second.mm2Rpc(any())).thenAnswer((call) async {
        final rpc = call.positionalArguments.single as Map;
        switch (rpc['method']) {
          case 'trade_preimage':
            final asset = rpc['params']['rel'];
            return (asset == platform ? platformReady : tokenReady)
                ? {'result': 'quoted'}
                : {
                    'error_type': 'NoSuchCoin',
                    'error': 'No such coin',
                    'error_data': {'coin': asset},
                  };
          case 'enable_eth_with_tokens':
            expect(rpc['params']['ticker'], platform);
            expect(rpc['params']['path_to_address']['address_id'], 1);
            expect(rpc['params']['nodes'], isNotEmpty);
            platformReady = allowPlatform;
            return platformReady
                ? {'result': {}}
                : {
                    'error_type': 'UnexpectedDerivationMethod',
                    'error': 'synthetic refusal',
                  };
          case 'get_enabled_coins':
            return {
              'result': {
                'coins': [
                  if (platformReady) {'ticker': platform},
                  if (tokenReady) {'ticker': token},
                ],
              },
            };
          case 'enable_erc20':
            expect(rpc['params']['ticker'], token);
            activations++;
            if (refuse) return {'error': 'synthetic refusal'};
            tokenReady = true;
            return {'result': {}};
          default:
            fail('Unexpected method');
        }
      });
      final quote = {
        'method': 'trade_preimage',
        'params': {'base': 'LCC-segwit', 'rel': token},
      };
      expect(
        (await sessions.mm2Rpc(quote))['error'],
        contains('UnexpectedDerivationMethod'),
      );
      expect(activations, 0);
      allowPlatform = true;
      final nativeQuote = {
        ...quote,
        'params': {'base': 'LCC', 'rel': platform},
      };
      expect((await sessions.mm2Rpc(nativeQuote))['result'], 'quoted');
      expect(activations, 0);
      platformReady = false;
      refuse = true;
      expect(
        (await sessions.mm2Rpc(quote))['error'],
        contains('could not activate'),
      );
      refuse = false;
      expect((await sessions.mm2Rpc(quote))['result'], 'quoted');
      expect(activations, 2);
      verifyNever(() => first.mm2Rpc(any()));
    });
  }
}
