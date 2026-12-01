import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/shared/utils/balance_utils.dart';

void main() {
  test('weights gains and losses by previous value', () {
    final result = summarizeWalletValues([
      (balance: 1.0, price: 200.0, percent: 100.0),
      (balance: 2.0, price: 25.0, percent: -50.0),
    ]);
    expect(result.totalUsd, 250);
    expect(result.change!.amount, 50);
    expect(result.change!.percent, 25);
  });
  test('missing or unusable history cannot masquerade as zero change', () {
    for (final rate in [null, -100.0, double.nan]) {
      final result = summarizeWalletValues([
        (balance: 1.0, price: 497.0, percent: rate),
      ]);
      expect(result.totalUsd, 497);
      expect(result.change, isNull);
    }
  });
  test(
    'known empty holdings may lack quotes but unknown holdings hide trend',
    () {
      final held = (balance: 2.0, price: 5.0, percent: 0.0);
      expect(
        summarizeWalletValues([
          held,
          (balance: 0.0, price: null, percent: null),
        ]).change!.percent,
        0,
      );
      expect(
        summarizeWalletValues([
          held,
          (balance: null, price: null, percent: null),
        ]).change,
        isNull,
      );
    },
  );
}
