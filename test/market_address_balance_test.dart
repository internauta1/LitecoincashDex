import 'package:flutter/material.dart';
import 'package:web_dex/views/wallet/common/swap_address_tag.dart';
import 'package:web_dex/services/dex_network/network_session.dart'
    show DexNetworkSession;
import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart'
    show BalanceInfo;
import 'package:komodo_defi_types/komodo_defi_types.dart' show PubkeyInfo;
import 'package:rational/rational.dart';
import 'package:web_dex/services/dex_network/market_address.dart';
import 'package:web_dex/services/dex_network/network_operations.dart';

PubkeyInfo entry(String? path, String amount) => PubkeyInfo(
  address: 'fixture',
  derivationPath: path,
  chain: null,
  coinTicker: 'LCC',
  balance: BalanceInfo(
    total: null,
    spendable: Decimal.parse(amount),
    unspendable: Decimal.zero,
  ),
);

void main() {
  const first = "m/44'/192'/0'/0/0";
  const second = "m/44'/192'/0'/0/1";
  testWidgets('wallet displays the network labels by path', (tester) async {
    final session = DexNetworkSession.instance;
    final previous = session.parallel;
    session.parallel = true;
    addTearDown(() => session.parallel = previous);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Column(
            children: [
              SwapAddressTag(address: entry(second, '0'), ticker: 'LCC'),
              SwapAddressTag(address: entry(first, '0'), ticker: 'LCC'),
              SwapAddressTag(
                address: entry("m/44'/192'/0'/1/0", '0'),
                ticker: 'LCC',
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Swap 8762'), findsOneWidget);
    expect(find.text('Swap 6133'), findsOneWidget);
  });
  test(
    'limits use the assigned address even if the address list is reversed',
    () {
      final keys = [entry(second, '0.2'), entry(first, '5')];
      bool allowed(DexNetwork network, String amount) =>
          withinAssignedMarketBalance(
            keys,
            'LCC',
            network,
            Rational.parse(amount),
          );
      expect(allowed(DexNetwork.komodo, '5'), isTrue);
      expect(allowed(DexNetwork.gleec, '0.2'), isTrue);
      expect(allowed(DexNetwork.gleec, '0.20000001'), isFalse);
      expect(allowed(DexNetwork.komodo, '5.2'), isFalse);
    },
  );
  test(
    'missing, ambiguous and change addresses cannot fund the second market',
    () {
      for (final keys in [
        [entry(null, '5')],
        [entry(first, '5')],
        [entry("m/44\'/192\'/0\'/1/1", '5')],
        [entry(second, '3'), entry(second, '2')],
      ]) {
        expect(
          withinAssignedMarketBalance(
            keys,
            'LCC',
            DexNetwork.gleec,
            Rational.one,
          ),
          isFalse,
        );
      }
    },
  );
}
