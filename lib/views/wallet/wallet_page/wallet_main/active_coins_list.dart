import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/asset_coin_extension.dart';
import 'package:web_dex/bloc/coins_bloc/coins_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/settings/settings_bloc.dart';
import 'package:web_dex/bloc/settings/settings_event.dart';
import 'package:web_dex/shared/widgets/coin_item/coin_item.dart';
import 'package:web_dex/shared/widgets/coin_item/coin_item_size.dart';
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
        final selection = sdk.walletAssets;
        return StreamBuilder<Set<String>>(
          stream: selection.changes,
          builder: (context, _) => WalletAssetFilter(
            coins: walletAssetRows(
              catalogue: state.coins,
              wallet: state.walletCoins,
              selected: selection.current,
            ),
            onShowAll: () => context.read<SettingsBloc>().add(
              HideZeroBalanceAssetsChanged(hideZeroBalanceAssets: false),
            ),
            searchPhrase: searchPhrase,
            hideZero: withBalance,
            showTestCoins: showTestCoins,
            changes: withBalance
                ? context.read<CoinsRepo>().balanceChanges.stream
                : null,
            balanceOf: (coin) => coin.lastKnownBalance(sdk)?.total,
            builder: (context, displayedCoins) =>
                _buildList(context, state, displayedCoins),
          ),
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

    final sorted = [
      ...sortByPriorityAndBalance(
        displayedCoins.where((coin) => !coin.isSuspended).toList(),
        context.sdk,
      ),
      ...displayedCoins.where((coin) => coin.isSuspended),
    ];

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
            if (coin.isSuspended) {
              return Padding(
                key: ValueKey('wallet-unavailable-${coin.id.id}'),
                padding: const EdgeInsets.only(bottom: 10),
                child: Material(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    title: CoinItem(coin: coin, size: CoinItemSize.large),
                    subtitle: Text(
                      LocaleKeys.privateKeyExportUnavailableBadge.tr(),
                    ),
                    trailing: TextButton(
                      onPressed: () =>
                          context.read<CoinsBloc>().retrySavedCoin(coin.id.id),
                      child: Text(LocaleKeys.retryButtonText.tr()),
                    ),
                  ),
                ),
              );
            }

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
