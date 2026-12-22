import 'package:app_theme/app_theme.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_ui/komodo_ui.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';
import 'package:web_dex/analytics/events.dart';
import 'package:web_dex/analytics/events/portfolio_events.dart';
import 'package:web_dex/analytics/wallet_load_timeline.dart';
import 'package:web_dex/bloc/analytics/analytics_bloc.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/assets_overview/bloc/asset_overview_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_bloc.dart';
import 'package:web_dex/bloc/settings/settings_bloc.dart';
import 'package:web_dex/bloc/settings/settings_event.dart';
import 'package:web_dex/common/screen.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/shared/constants.dart';
import 'package:web_dex/shared/utils/balance_utils.dart';
import 'package:web_dex/shared/utils/utils.dart';
import 'package:web_dex/views/wallet/wallet_page/wallet_main/balance_summary_widget.dart';
import 'package:web_dex/views/wallet/wallet_page/wallet_main/wallet_asset_filter.dart';

class WalletOverview extends StatefulWidget {
  const WalletOverview({
    super.key,
    this.onPortfolioGrowthPressed,
    this.onPortfolioProfitLossPressed,
    this.onAssetsPressed,
  });

  final VoidCallback? onPortfolioGrowthPressed;
  final VoidCallback? onPortfolioProfitLossPressed;
  final VoidCallback? onAssetsPressed;

  @override
  State<WalletOverview> createState() => _WalletOverviewState();
}

class _WalletOverviewState extends State<WalletOverview> {
  bool _logged = false;
  static const double _desktopCaptionHeight = 20;

  @override
  Widget build(BuildContext context) {
    final themeCustom = Theme.of(context).brightness == Brightness.dark
        ? Theme.of(context).extension<ThemeCustomDark>()!
        : Theme.of(context).extension<ThemeCustomLight>()!;
    final hideBalances = context.select(
      (SettingsBloc bloc) => bloc.state.hideBalances,
    );

    return BlocBuilder<CoinsBloc, CoinsState>(
      builder: (context, state) {
        if (state.coins.isEmpty) return _buildSpinner();
        final portfolioAssetsOverviewBloc = context.watch<AssetOverviewBloc>();
        final int assetCount = state.walletCoins.length;

        // Get asset overview state data
        final stateWithData =
            portfolioAssetsOverviewBloc.state
                is PortfolioAssetsOverviewLoadSuccess
            ? portfolioAssetsOverviewBloc.state
                  as PortfolioAssetsOverviewLoadSuccess
            : null;

        final overviewUnavailable =
            portfolioAssetsOverviewBloc.state is AssetOverviewLoadFailure;

        // Calculate the total balance from the SDK balances and market data
        // interfaces rather than the PortfolioGrowthBloc - limited coin
        // coverage and dependent on OHLC API request limits.
        final walletTotal = computeWalletTotalUsdDetailed(
          coins: state.walletCoins.values,
          coinsState: state,
          sdk: context.sdk,
        );
        final double? totalBalance = walletTotal.totalUsd;

        // The first frame in which the user can actually see their money.
        // `takeElapsedMs` returns non-null exactly once per session, so this
        // needs no latch of its own and cannot double-report across rebuilds.
        if (totalBalance != null) {
          final elapsedMs = WalletLoadTimeline.instance.takeElapsedMs();
          if (elapsedMs != null) {
            context.read<AnalyticsBloc>().logEvent(
              TimeToFirstBalanceEventData(
                timeToFirstBalanceMs: elapsedMs,
                assetCount: walletTotal.assetCount,
                pricedAssetCount: walletTotal.pricedAssetCount,
                walletType:
                    context.read<AuthBloc>().state.currentUser?.isHd ?? false
                    ? 'hd'
                    : 'iguana',
              ),
            );
          }
        }

        if (!_logged && stateWithData != null && totalBalance != null) {
          context.read<AnalyticsBloc>().logEvent(
            PortfolioViewedEventData(
              totalCoins: assetCount,
              totalValueUsd: stateWithData.totalValue.value,
            ),
          );
          _logged = true;
        }

        // Create the statistic cards - replace first card with BalanceSummaryWidget for mobile
        final List<Widget> statisticCards = [
          // For mobile, use BalanceSummaryWidget; for desktop, use StatisticCard
          if (isMobile) ...[
            BalanceSummaryWidget(
              totalBalance: totalBalance,
              changeAmount: walletTotal.change?.amount,
              changePercentage: walletTotal.change?.percent,
              onTap: widget.onAssetsPressed,
              onLongPress: totalBalance != null && !hideBalances
                  ? () {
                      final formattedValue = NumberFormat.currency(
                        symbol: '\$',
                      ).format(totalBalance);
                      copyToClipBoard(context, formattedValue);
                    }
                  : null,
              hideBalances: hideBalances,
              onToggleHideBalances: () {
                context.read<SettingsBloc>().add(
                  HideBalancesChanged(hideBalances: !hideBalances),
                );
              },
            ),
          ] else ...[
            StatisticCard(
              key: const Key('overview-current-value'),
              caption: SizedBox(
                height: _desktopCaptionHeight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(LocaleKeys.yourBalance.tr()),
                    const SizedBox(width: 4),
                    _BalancePrivacyToggleButton(hideBalances: hideBalances),
                  ],
                ),
              ),
              value: totalBalance,
              valueText: hideBalances && totalBalance != null
                  ? '\$$maskedBalanceText'
                  : null,
              onTap: widget.onAssetsPressed,
              onLongPress: totalBalance != null && !hideBalances
                  ? () {
                      final formattedValue = NumberFormat.currency(
                        symbol: '\$',
                      ).format(totalBalance);
                      copyToClipBoard(context, formattedValue);
                    }
                  : null,
              trendWidget: walletTotal.change != null && !hideBalances
                  ? TrendPercentageText(
                      percentage: walletTotal.change!.percent,
                      upColor: themeCustom.increaseColor,
                      downColor: themeCustom.decreaseColor,
                      value: walletTotal.change!.amount,
                      valueFormatter: NumberFormat.currency(
                        symbol: '\$',
                      ).format,
                    )
                  : null,
            ),
          ],
          StatisticCard(
            key: const Key('overview-all-time-investment'),
            caption: WalletHistoryCaption(
              title: LocaleKeys.allTimeInvestment.tr(),
              overview: stateWithData,
              hideBalances: hideBalances,
              explanation:
                  'All positive balance changes at daily USD prices. '
                  'Deposits, transfers and swap receipts can all count.',
            ),
            value: stateWithData?.totalInvestment.value,
            valueText: hideBalances && stateWithData != null
                ? '\$$maskedBalanceText'
                : overviewUnavailable
                ? 'Unavailable'
                : null,
            onTap: widget.onPortfolioGrowthPressed,
            onLongPress: stateWithData != null && !hideBalances
                ? () {
                    final formattedValue = NumberFormat.currency(
                      symbol: '\$',
                    ).format(stateWithData.totalInvestment.value);
                    copyToClipBoard(context, formattedValue);
                  }
                : null,
            trendWidget: ActionChip(
              avatar: Icon(Icons.pie_chart, size: 16),
              onPressed: widget.onAssetsPressed,
              visualDensity: const VisualDensity(vertical: -4),
              label: StreamBuilder<Set<String>>(
                stream: context.sdk.walletAssets.changes,
                builder: (context, _) => Text(
                  LocaleKeys.assetNumber.plural(
                    walletAssetRows(
                      catalogue: state.coins,
                      wallet: state.walletCoins,
                      selected: context.sdk.walletAssets.current,
                    ).length,
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          StatisticCard(
            key: const Key('overview-all-time-profit'),
            caption: WalletHistoryCaption(
              title: LocaleKeys.allTimeProfit.tr(),
              overview: stateWithData,
              hideBalances: hideBalances,
              explanation:
                  'Outgoing amounts at daily USD prices minus the '
                  'cost of the oldest units received first (FIFO). Withdrawals '
                  'can count too. The percentage divides this estimate by gross inflows.',
            ),
            value: stateWithData?.profitAmount.value,
            valueText: hideBalances && stateWithData != null
                ? '\$$maskedBalanceText'
                : overviewUnavailable
                ? 'Unavailable'
                : null,
            onTap: widget.onPortfolioProfitLossPressed,
            onLongPress: stateWithData != null && !hideBalances
                ? () {
                    final formattedValue = NumberFormat.currency(
                      symbol: '\$',
                    ).format(stateWithData.profitAmount.value);
                    copyToClipBoard(context, formattedValue);
                  }
                : null,
            trendWidget: stateWithData != null && !hideBalances
                ? TrendPercentageText(
                    percentage: stateWithData.profitIncreasePercentage,
                    upColor: themeCustom.increaseColor,
                    downColor: themeCustom.decreaseColor,
                  )
                : null,
          ),
        ];

        if (isMobile) {
          return StatisticsCarousel(cards: statisticCards);
        }

        return Row(
          spacing: 24,
          children: statisticCards.map((card) {
            return Expanded(child: card);
          }).toList(),
        );
      },
    );
  }

  Widget _buildSpinner() {
    return const Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [Padding(padding: EdgeInsets.all(20.0), child: UiSpinner())],
    );
  }
}

class WalletHistoryCaption extends StatelessWidget {
  const WalletHistoryCaption({
    super.key,
    required this.title,
    required this.explanation,
    required this.overview,
    required this.hideBalances,
  });

  final String title;
  final String explanation;
  final PortfolioAssetsOverviewLoadSuccess? overview;
  final bool hideBalances;

  @override
  Widget build(BuildContext context) {
    final data = overview;
    final coverage = data == null
        ? ''
        : ' (${data.assetsCount}/${data.requestedAssetCount})';
    final details = [
      explanation,
      if (data != null) ...[
        'History available for ${data.assetsCount} of '
            '${data.requestedAssetCount} non-test assets. '
            'Saved history may be up to 24 hours old.',
        if (!hideBalances) ...[
          if (data.testAssetIds.isNotEmpty)
            'Test assets excluded — ${data.testAssetIds.join(', ')}',
          if (data.inactiveAssetIds.isNotEmpty)
            'Inactive — ${data.inactiveAssetIds.join(', ')}',
          if (data.unavailableAssetIds.isNotEmpty)
            'History or prices unavailable — ${data.unavailableAssetIds.join(', ')}',
        ],
      ],
    ];
    return SizedBox(
      height: _WalletOverviewState._desktopCaptionHeight,
      child: Row(
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('$title$coverage', maxLines: 1),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: details.join('\n\n'),
            constraints: const BoxConstraints(maxWidth: 350),
            triggerMode: TooltipTriggerMode.tap,
            showDuration: const Duration(seconds: 12),
            child: const Icon(Icons.info_outline, size: 16),
          ),
        ],
      ),
    );
  }
}

class _BalancePrivacyToggleButton extends StatelessWidget {
  const _BalancePrivacyToggleButton({required this.hideBalances});

  final bool hideBalances;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: LocaleKeys.hideBalancesTitle.tr(),
      child: InkResponse(
        key: const Key('wallet-overview-privacy-toggle'),
        radius: 16,
        onTap: () {
          context.read<SettingsBloc>().add(
            HideBalancesChanged(hideBalances: !hideBalances),
          );
        },
        child: Icon(
          hideBalances
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined,
          size: 20,
        ),
      ),
    );
  }
}

/// A carousel widget that displays statistics cards with page indicators
class StatisticsCarousel extends StatefulWidget {
  final List<Widget> cards;

  const StatisticsCarousel({super.key, required this.cards});

  @override
  State<StatisticsCarousel> createState() => _StatisticsCarouselState();
}

// TODO: Refactor into a generic card carousel widget and move to `komodo_ui`
class _StatisticsCarouselState extends State<StatisticsCarousel> {
  final PageController _pageController = PageController();
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _pageController.addListener(() {
      int next = _pageController.page?.round() ?? 0;
      if (_currentPage != next) {
        setState(() {
          _currentPage = next;
        });
      }
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 160,
          child: PageView.builder(
            controller: _pageController,
            itemCount: widget.cards.length,
            physics: const ClampingScrollPhysics(),
            itemBuilder: (context, index) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0),
                child: widget.cards[index],
              );
            },
          ),
        ),
        const SizedBox(height: 16),
        // Page indicators
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(
            widget.cards.length,
            (index) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4.0),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                height: 8,
                width: _currentPage == index ? 24 : 8,
                decoration: BoxDecoration(
                  color: _currentPage == index
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
