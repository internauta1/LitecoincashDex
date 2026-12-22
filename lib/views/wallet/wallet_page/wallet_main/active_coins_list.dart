import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/asset_coin_extension.dart';
import 'package:web_dex/bloc/coins_bloc/coins_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/settings/settings_bloc.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/coin_utils.dart';
import 'package:web_dex/shared/utils/utils.dart';
import 'package:web_dex/services/arrr_activation/arrr_activation_service.dart';

import 'package:web_dex/views/wallet/wallet_page/common/expandable_coin_list_item.dart';
import 'package:web_dex/views/wallet/wallet_page/common/zhtlc/zhtlc_activation_status_bar.dart';
import 'package:web_dex/views/wallet/wallet_page/wallet_main/wallet_asset_filter.dart';

class ActiveCoinsList extends StatelessWidget {
  const ActiveCoinsList({
    super.key,
    required this.searchPhrase,
    required this.withBalance,
    required this.onCoinItemTap,
    this.onStatisticsTap,
    this.arrrActivationService,
  });

  final String searchPhrase;
  final bool withBalance;
  final Function(Coin) onCoinItemTap;
  final void Function(Coin)? onStatisticsTap;
  final ArrrActivationService? arrrActivationService;

  @override
  Widget build(BuildContext context) {
    final showTestCoins = context.select(
      (SettingsBloc bloc) => bloc.state.testCoinsEnabled,
    );
    return BlocBuilder<CoinsBloc, CoinsState>(
      builder: (context, state) {
        final sdk = context.sdk;
        return WalletAssetFilter(
          coins: state.walletCoins.values.toList(),
          searchPhrase: searchPhrase,
          hideZero: withBalance,
          showTestCoins: showTestCoins,
          changes: withBalance
              ? context.read<CoinsRepo>().balanceChanges.stream
              : null,
          balanceOf: (coin) => coin.lastKnownBalance(sdk)?.total,
          builder: (context, displayedCoins) =>
              _buildList(context, state, displayedCoins),
        );
      },
    );
  }

  Widget _buildList(
    BuildContext context,
    CoinsState state,
    List<Coin> displayedCoins,
  ) {
    if (displayedCoins.isEmpty &&
        (searchPhrase.trim().isNotEmpty ||
            withBalance ||
            state.walletCoins.isNotEmpty)) {
      return SliverToBoxAdapter(
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.all(8.0),
          child: SelectableText(LocaleKeys.walletPageNoSuchAsset.tr()),
        ),
      );
    }

    final sorted = sortByPriorityAndBalance(displayedCoins, context.sdk);

    return SliverMainAxisGroup(
      slivers: [
        // ZHTLC Activation Status Bar
        if (arrrActivationService != null)
          SliverToBoxAdapter(
            child: ZhtlcActivationStatusBar(
              activationService: arrrActivationService!,
            ),
          ),

        // Coin List
        SliverList.builder(
          itemCount: sorted.length,
          itemBuilder: (context, index) {
            final coin = sorted[index];

            // Pubkeys are requested by CoinsBloc when a coin reaches the
            // active state. Dispatching from here re-fired for every row on
            // every emission, and each response emitted again.
            return Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: ExpandableCoinListItem(
                // Changed from ExpandableCoinListItem
                key: Key('coin-list-item-${coin.abbr.toLowerCase()}'),
                coin: coin,
                pubkeys: state.pubkeys[coin.abbr],
                isSelected: false,
                onTap: () => onCoinItemTap(coin),
                onStatisticsTap: onStatisticsTap == null
                    ? null
                    : () => onStatisticsTap!(coin),
              ),
            );
          },
        ),
      ],
    );
  }
}
