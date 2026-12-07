import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/shared/trading/trading_asset_policy.dart';

void main() {
  test(
    'ZEC and ARRR stay wallet-only offline and in both order directions',
    () {
      const config = 'sdk/packages/komodo_defi_framework/assets/config';
      final metadata =
          jsonDecode(File('$config/coins_config.json').readAsStringSync())
              as Map;
      final engines =
          jsonDecode(File('$config/coins.json').readAsStringSync()) as List;
      for (final ticker in ['ZEC', 'ARRR']) {
        expect(metadata[ticker]['wallet_only'], isTrue);
        expect(
          engines.singleWhere((coin) => coin['coin'] == ticker)['wallet_only'],
          isTrue,
        );
        expect(canTradeAssetPair(ticker, 'LCC'), isFalse);
        expect(canTradeAssetPair('LCC', ticker), isFalse);
      }
      expect(canTradeAssetPair('LCC', 'LTC'), isTrue);
    },
  );
}
