import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/services/dex_network/token_swap_guard.dart';

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
  const patchedBuild =
      bool.fromEnvironment('LCC_NEXT_WINDOWS_8762') &&
      bool.fromEnvironment('LCC_NEXT_VERIFIED_TOKEN_PAYMENTS');
  final guard = TokenSwapGuard();
  setUp(
    () => guard.configure([
      {
        'coin': 'N',
        'protocol': {'type': 'ETH'},
      },
      {
        'coin': 'U',
        'protocol': {'type': 'UTXO'},
      },
      {
        'coin': 'T',
        'protocol': {'type': 'ERC20'},
      },
    ]),
  );
  test('both token sides, nested RPC and unknown protocols', () {
    for (final method in ['buy', 'sell', 'setprice']) {
      for (final pair in [
        {'base': 'U', 'rel': 'T'},
        {'base': 'T', 'rel': 'N'},
        {'base': 'U', 'rel': 'unknown'},
      ]) {
        final allowed = patchedBuild && !pair.containsValue('unknown');
        for (final request in [
          {'method': method, ...pair},
          {'method': method, 'params': pair},
        ]) {
          if (allowed) {
            guard.check(request);
          } else {
            expect(() => guard.check(request), throwsStateError);
          }
        }
      }
      guard.check({'method': method, 'base': 'N', 'rel': 'U'});
    }
  });
  test('all enabled bot pairs must qualify; management remains available', () {
    final cfg = {
      'a': {'base': 'N', 'rel': 'U'},
      'b': {'base': 'T', 'rel': 'U', 'enable': true},
    };
    final request = {
      'method': 'start_simple_market_maker_bot',
      'params': {'cfg': cfg},
    };
    if (patchedBuild) {
      guard.check(request);
      cfg['b']!['rel'] = 'unknown';
    }
    expect(() => guard.check(request), throwsStateError);
    for (final method in [
      'cancel_order',
      'my_orders',
      'my_swap_status',
      'recover_funds_of_swap',
      'stop_simple_market_maker_bot',
    ]) {
      guard.check({'method': method});
    }
  });
}
