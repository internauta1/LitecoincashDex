import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/services/dex_network/token_swap_guard.dart';

void main() {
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
        expect(
          () => guard.check({'method': method, ...pair}),
          throwsStateError,
        );
        expect(
          () => guard.check({'method': method, 'params': pair}),
          throwsStateError,
        );
      }
      guard.check({'method': method, 'base': 'N', 'rel': 'U'});
    }
  });
  test('all enabled bot pairs must qualify; management remains available', () {
    final cfg = {
      'a': {'base': 'N', 'rel': 'U'},
      'b': {'base': 'T', 'rel': 'U', 'enable': true},
    };
    expect(
      () => guard.check({
        'method': 'start_simple_market_maker_bot',
        'params': {'cfg': cfg},
      }),
      throwsStateError,
    );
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
