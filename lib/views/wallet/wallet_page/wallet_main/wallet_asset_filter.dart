import 'package:decimal/decimal.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/coin_utils.dart';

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
    super.key,
  });

  final List<Coin> coins;
  final String searchPhrase;
  final bool hideZero;
  final bool showTestCoins;
  final Stream<Coin>? changes;
  final Decimal? Function(Coin) balanceOf;
  final Widget Function(BuildContext, List<Coin>) builder;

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
          if (!coin.isActive && !coin.isActivating) return false;
          if (!showTestCoins && coin.isTestCoin) return false;
          // An unknown balance or pending activation is not a known zero.
          return !hideZero ||
              coin.isActivating ||
              balanceOf(coin) != Decimal.zero;
        }).toList();
        return SliverMainAxisGroup(
          slivers: [
            if (visible.length < coins.length)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 8),
                  child: Text(
                    '${visible.length} / ${coins.length} ${LocaleKeys.assets.tr()}',
                    key: const Key('wallet-visible-count'),
                    style: Theme.of(context).textTheme.bodySmall,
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
