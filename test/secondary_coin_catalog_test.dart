import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/src/config/legacy_kdf_coins.dart';
import 'package:web_dex/services/dex_network/secondary_coin_catalog.dart';

void main() {
  test('6133 restores EVM protocols from the real 8762 startup catalogue', () {
    final raw =
        (jsonDecode(
                  File(
                    'sdk/packages/komodo_defi_framework/assets/config/coins.json',
                  ).readAsStringSync(),
                )
                as List)
            .cast<Map<String, dynamic>>();
    final legacy = coinsForLegacyKdf(raw);
    final before = jsonEncode(legacy);
    final secondary = secondaryCoinCatalog(legacy);
    for (var i = 0; i < raw.length; i++) {
      final original = raw[i];
      if (original['protocol']?['type'] == 'ETH') {
        expect(
          secondary[i]['protocol']['protocol_data']['chain_id'],
          original['chain_id'],
          reason: original['coin'],
        );
      } else {
        expect(secondary[i], original);
      }
    }
    expect(
      secondary.firstWhere(
        (c) => c['coin'] == 'POL',
      )['protocol']['protocol_data']['chain_id'],
      137,
    );
    expect(jsonEncode(legacy), before);
    expect(secondaryCoinCatalog(secondary), secondary);
  });

  test('conflicting EVM IDs are rejected', () {
    expect(
      () => secondaryCoinCatalog([
        {
          'chain_id': 1,
          'protocol': {
            'type': 'ETH',
            'protocol_data': {'chain_id': 137},
          },
        },
      ]),
      throwsFormatException,
    );
  });
}
