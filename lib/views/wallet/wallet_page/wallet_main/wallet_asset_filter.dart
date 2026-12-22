import 'package:decimal/decimal.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/coin_utils.dart';
import 'package:web_dex/model/kdf_auth_metadata_extension.dart';

/// Wallet selections persist across failed connections. Only add placeholders
/// to the view, never to the list used for trading, addresses or balances.
List<Coin> walletAssetRows({
  required Map<String, Coin> catalogue,
  required Map<String, Coin> wallet,
  required Iterable<String> selected,
}) {
  final rows = <String, Coin>{
    for (final entry in wallet.entries)
      if (entry.value.isActive || entry.value.isActivating)
        entry.key: entry.value,
  };
  for (final saved in selected) {
    for (final id in activatedCoinIdCandidates(saved)) {
      if (rows.containsKey(id)) break;
      final coin = catalogue[id];
      if (coin == null) continue;
      if (coin.state != CoinState.hidden) {
        rows[id] = coin.copyWith(state: CoinState.suspended);
      }
      break;
    }
  }
  return rows.values.toList();
}

/// Filter the current wallet snapshot without activating assets or fetching
/// balances. The overview keeps its unfiltered wallet count.
class WalletAssetFilter extends StatelessWidget {
  const WalletAssetFilter({
    required this.coins,
    required this.searchPhrase,
    required this.hideZero,
    required this.showTestCoins,
    required this.changes,
    required this.balanceOf,
    required this.builder,
    this.onShowAll,
    super.key,
  });

  final List<Coin> coins;
  final String searchPhrase;
  final bool hideZero;
  final bool showTestCoins;
  final Stream<Coin>? changes;
  final Decimal? Function(Coin) balanceOf;
  final Widget Function(BuildContext, List<Coin>) builder;
  final VoidCallback? onShowAll;

  @override
  Widget build(BuildContext context) {
    // CoinsBloc can suppress an equal Coin when only the SDK balance changes.
    // Listen to the existing broadcast while filtering, including hidden rows.
    return StreamBuilder<Coin>(
      stream: hideZero ? changes : null,
      builder: (context, _) {
        final visible = filterCoinsByPhrase(coins, searchPhrase.trim()).where((
          coin,
        ) {
          if (!coin.isActive && !coin.isActivating && !coin.isSuspended) {
            return false;
          }
          if (!showTestCoins && coin.isTestCoin) return false;
          // An unknown balance or pending activation is not a known zero.
          return !hideZero ||
              !coin.isActive ||
              searchPhrase.trim().isNotEmpty ||
              balanceOf(coin) != Decimal.zero;
        }).toList();
        return SliverMainAxisGroup(
          slivers: [
            if (visible.length < coins.length)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 8),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    children: [
                      Text(
                        '${visible.length} / ${coins.length} ${LocaleKeys.assets.tr()}',
                        key: const Key('wallet-visible-count'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (hideZero &&
                          searchPhrase.trim().isEmpty &&
                          onShowAll != null &&
                          visible.length <
                              coins
                                  .where((c) => showTestCoins || !c.isTestCoin)
                                  .length)
                        TextButton(
                          key: const Key('wallet-show-all'),
                          onPressed: onShowAll,
                          child: const Text('Show all assets'),
                        ),
                    ],
                  ),
                ),
              ),
            builder(context, visible),
          ],
        );
      },
    );
  }
}
