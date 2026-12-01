import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:web_dex/bloc/coins_bloc/coins_bloc.dart';
import 'package:web_dex/model/coin.dart';

/// Aggregates USD wallet value for display in wallet chrome (top bar, overview).
///
/// Uses [KomodoDefiSdk.balances.lastKnown] for spendable amounts and
/// [CoinsState.getPriceForAsset] for USD prices. Those prices come from the CEX
/// feed cached in [CoinsState.prices] (updated via [CoinsBloc] polling), not from
/// [KomodoDefiSdk.marketData.priceIfKnown]. Sorting, portfolio growth, and other
/// features may still use SDK pricing; sources can diverge by design until a
/// single SDK pricing path is adopted.
double? computeWalletTotalUsd({
  required Iterable<Coin> coins,
  required CoinsState coinsState,
  required KomodoDefiSdk sdk,
}) => computeWalletTotalUsdDetailed(
  coins: coins,
  coinsState: coinsState,
  sdk: sdk,
).totalUsd;

/// [computeWalletTotalUsd] plus how much of the wallet the total covers.
///
/// The coverage count exists for the `time_to_first_balance` metric: the total
/// turns non-null as soon as *one* asset has both a balance and a price, so the
/// timing is only interpretable next to how many assets that was out of how
/// many are held. One priced asset out of forty at 900ms and forty out of forty
/// at 900ms are very different outcomes and would otherwise be the same number.
({
  double? totalUsd,
  int pricedAssetCount,
  int assetCount,
  WalletDayChange? change,
})
computeWalletTotalUsdDetailed({
  required Iterable<Coin> coins,
  required CoinsState coinsState,
  required KomodoDefiSdk sdk,
}) {
  return summarizeWalletValues(
    coins.map((coin) {
      final quote = coinsState.getPriceForAsset(coin.id);
      return (
        balance: sdk.balances.lastKnown(coin.id)?.spendable.toDouble(),
        price: quote?.price?.toDouble(),
        percent: quote?.change24h?.toDouble(),
      );
    }),
  );
}

typedef WalletDayChange = ({double amount, double percent});

/// Values today's holdings at both prices. Deposits and withdrawals are
/// outside this price-only comparison.
({
  double? totalUsd,
  int pricedAssetCount,
  int assetCount,
  WalletDayChange? change,
})
summarizeWalletValues(
  Iterable<({double? balance, double? price, double? percent})> positions,
) {
  var pricedAssetCount = 0;
  var assetCount = 0;
  var total = 0.0;
  var previous = 0.0;
  var complete = true;
  for (final position in positions) {
    assetCount++;
    final (:balance, :price, :percent) = position;
    if (balance == null ||
        !balance.isFinite ||
        balance < 0 ||
        price == null ||
        !price.isFinite ||
        price <= 0) {
      if (balance != 0) complete = false;
      continue;
    }
    pricedAssetCount++;
    final value = balance * price;
    total += value;
    if (balance == 0) continue;
    if (percent == null || !percent.isFinite || percent <= -100) {
      complete = false;
    } else {
      previous += value / (1 + percent / 100);
    }
  }
  final amount = total - previous;
  final percent = previous > 0 ? amount / previous * 100 : double.nan;
  return (
    totalUsd: pricedAssetCount == 0 || !total.isFinite
        ? null
        : total > 0 && total < 0.01
        ? 0.01
        : total,
    pricedAssetCount: pricedAssetCount,
    assetCount: assetCount,
    change: complete && percent.isFinite
        ? (amount: amount, percent: percent)
        : null,
  );
}
