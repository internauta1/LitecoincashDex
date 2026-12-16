import 'package:web_dex/bloc/cex_market_data/common/session_portfolio.dart';
import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';
import 'history_notice.dart';
import 'package:dragon_charts_flutter/dragon_charts_flutter.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_ui/komodo_ui.dart' show AssetIcon;
import 'package:komodo_ui_kit/komodo_ui_kit.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/portfolio_growth/portfolio_growth_bloc.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/wallet.dart';
import 'package:web_dex/shared/utils/formatters.dart';
import 'package:web_dex/shared/utils/utils.dart';
import 'package:web_dex/views/wallet/wallet_page/charts/coin_prices_chart.dart';

class PortfolioGrowthChart extends StatefulWidget {
  const PortfolioGrowthChart({
    super.key,
    required this.initialCoins,
    this.observations,
    this.owner,
  });
  final SessionPortfolio? observations;
  final String? owner;

  final List<Coin> initialCoins;

  @override
  State<PortfolioGrowthChart> createState() => _PortfolioGrowthChartState();
}

class _PortfolioGrowthChartState extends State<PortfolioGrowthChart> {
  Coin? _filter;
  List<Coin> get _selectedCoins =>
      _filter == null ? widget.initialCoins : [_filter!];

  Coin? get _singleCoinOrNull => _selectedCoins.singleOrNull;
  bool get _isSingleCoinSelected => _selectedCoins.length == 1;

  // Determines if the chart is shown in the wallet overview or on a
  // coin's page. Consider changing this to a widget parameter if needed.
  bool get _isCoinPage => widget.initialCoins.length == 1;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<PortfolioGrowthBloc, PortfolioGrowthState>(
      builder: (BuildContext context, PortfolioGrowthState state) {
        final now = DateTime.now();
        final session = state.selectedPeriod <= const Duration(days: 1)
            ? widget.observations?.series(
                _selectedCoins.where((c) => !c.isTestCoin).map((c) => c.abbr),
                now,
                state.selectedPeriod,
                dailyValues:
                    state is PortfolioGrowthChartLoadSuccess &&
                        state.dailyOwner.isNotEmpty &&
                        state.dailyOwner == widget.owner
                    ? state.dailyValues
                    : const {},
              )
            : null;
        Widget? historyError() {
          if (state is GrowthChartLoadFailure && state.issues.isNotEmpty) {
            return HistoryNotice(
              issues: state.issues,
              profit: false,
              hasResponses: state.hasResponses,
              retry: () => _reload(state.selectedPeriod),
            );
          }
          if (state is GrowthChartLoadFailure) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Transaction history is unavailable. Try again later.',
                    key: Key('growth-history-error'),
                  ),
                  TextButton(
                    onPressed: () => _reload(state.selectedPeriod),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            );
          }
          if (state is PortfolioGrowthChartUnsupported) {
            return const Center(
              child: Text('Portfolio history is not supported for this asset.'),
            );
          }
          return null;
        }

        final error = session == null ? historyError() : null;
        if (widget.observations == null && error != null) return error;
        final window = ChartPeriod(
          session?.points ??
              (state is PortfolioGrowthChartLoadSuccess
                  ? state.portfolioGrowth
                  : const []),
          state.selectedPeriod,
          end: now,
        );
        final partial =
            session == null &&
            state is PortfolioGrowthChartLoadSuccess &&
            state.missingAssets.isNotEmpty;

        final growth = partial ? null : window.fundedChange;
        final base = window.growthBase;
        final first = window.points.isEmpty
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                window.points.first.x.toInt(),
              );
        final shortAxis =
            session != null &&
            first != null &&
            now.difference(first).inMinutes < 10;
        final chartData = window.points
            .map((p) => ChartData(x: p.x, y: p.y))
            .toList();
        final totalValue = window.lastValue ?? double.nan;
        // A flat series still needs a nonzero vertical axis span.
        final flat =
            chartData.isNotEmpty && chartData.every((p) => p.y == totalValue);
        final padding = totalValue.abs() < 2 ? 0.02 : totalValue.abs() * 0.01;
        final (dateAxisLabelCount, dateAxisLabelFormat) =
            PriceChartPage.dateAxisLabelCountFormat(state.selectedPeriod);

        final isChartLoading =
            (state is! PortfolioGrowthChartLoadSuccess &&
                state is! PortfolioGrowthChartUnsupported) ||
            (state is PortfolioGrowthChartLoadSuccess && state.isUpdating);

        return Card(
          clipBehavior: Clip.antiAlias,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            color: Theme.of(context).colorScheme.surface,
            child: Column(
              children: [
                if (session != null)
                  SessionCoverage(
                    first: first,
                    daily: session.daily,
                    cached:
                        state is PortfolioGrowthChartLoadSuccess &&
                        state.savedAssets.isNotEmpty,
                    missing: session.missing,
                    observations: widget.observations!,
                  )
                else if (session == null &&
                    state is PortfolioGrowthChartLoadSuccess &&
                    (state.missingAssets.isNotEmpty ||
                        state.savedAssets.isNotEmpty))
                  HistoryNotice(
                    issues: state.missingAssets,
                    saved: state.savedAssets,
                    profit: false,
                    hasResponses: true,
                    hasChart: true,
                    retry: () => _reload(state.selectedPeriod),
                  ),
                MarketChartHeaderControls(
                  emptySelectAllowed: widget.initialCoins.length > 1,
                  title: Text(
                    _singleCoinOrNull?.abbr == null
                        ? LocaleKeys.portfolioGrowth.tr()
                        : LocaleKeys.growth.tr(),
                  ),
                  leadingIcon: _singleCoinOrNull == null
                      ? null
                      : AssetIcon.ofTicker(_singleCoinOrNull!.abbr, size: 24),
                  leadingText: Text(
                    window.lastValue == null
                        ? '--'
                        : NumberFormat.currency(
                            symbol: '\$',
                            decimalDigits: 2,
                          ).format(totalValue),
                  ),
                  availableCoins: widget.initialCoins
                      .map((coin) => coin.id)
                      .toList(),
                  selectedCoinId: _singleCoinOrNull?.abbr,
                  onCoinSelected: _isCoinPage ? null : _showSpecificCoin,
                  centreAmount: totalValue,
                  percentageIncrease: growth,
                  selectedPeriod: state.selectedPeriod,
                  onPeriodChanged: (selected) {
                    if (selected == null) {
                      return;
                    }

                    final user = context.read<AuthBloc>().state.currentUser;
                    final walletId = user!.wallet.id;
                    context.read<PortfolioGrowthBloc>().add(
                      PortfolioGrowthPeriodChanged(
                        selectedPeriod: selected,
                        coins: _selectedCoins,
                        walletId: walletId,
                      ),
                    );
                  },
                ),
                if (growth != null &&
                    base != null &&
                    base.x != window.points.first.x)
                  Text(
                    'Balance change since first positive value on ${DateFormat(session == null ? "dd MMM yyyy" : "dd MMM HH:mm:ss").format(DateTime.fromMillisecondsSinceEpoch(base.x.toInt()))}',
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                else if (growth == null && window.points.length >= 2)
                  Text(
                    partial
                        ? 'Percentage unavailable for incomplete portfolio history'
                        : 'Waiting for two comparable readings from a positive balance',
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                else
                  const Gap(16),
                Expanded(
                  child:
                      error ??
                      (session != null && chartData.length < 2
                          ? Center(
                              child: Text(
                                chartData.isEmpty
                                    ? 'Waiting for wallet balances and prices.'
                                    : 'First reading saved. Comparing again in about 10 seconds.',
                              ),
                            )
                          : state is PortfolioGrowthChartLoadSuccess &&
                                chartData.isEmpty
                          ? const Center(
                              child: Text(
                                'No portfolio values recorded for this period.',
                                key: Key('growth-history-empty'),
                              ),
                            )
                          : LineChart(
                              rangeExtent: flat
                                  ? ChartExtent.withBounds(
                                      min: totalValue - padding,
                                      max: totalValue + padding,
                                    )
                                  : const ChartExtent.tight(
                                      paddingPortion: 0.1,
                                    ),
                              elements: [
                                ChartDataSeries(
                                  data: chartData,
                                  color:
                                      (_isSingleCoinSelected
                                          ? getCoinColor(
                                              _singleCoinOrNull!.abbr,
                                            )
                                          : null) ??
                                      Theme.of(context).colorScheme.primary,
                                ),
                                ChartGridLines(
                                  isVertical: false,
                                  count: flat ? 4 : 5,
                                ),
                                ChartAxisLabels(
                                  isVertical: true,
                                  count: flat ? 4 : 5,
                                  labelBuilder: (value) => flat
                                      ? NumberFormat.simpleCurrency(
                                          locale: 'en_US',
                                          decimalDigits: 2,
                                        ).format(
                                          value.abs() < 0.005 ? 0 : value,
                                        )
                                      : NumberFormat.compactSimpleCurrency(
                                          // symbol: '\$',
                                          // USD Locale
                                          locale: 'en_US',
                                          // )..maximumFractionDigits = 2
                                        ).format(value),
                                ),
                                ChartAxisLabels(
                                  isVertical: false,
                                  count: shortAxis ? 4 : dateAxisLabelCount,
                                  labelBuilder: (value) {
                                    return (shortAxis
                                            ? DateFormat('HH:mm:ss')
                                            : dateAxisLabelFormat)
                                        .format(
                                          DateTime.fromMillisecondsSinceEpoch(
                                            value.toInt(),
                                          ),
                                        );
                                  },
                                ),
                              ],
                              backgroundColor: Theme.of(
                                context,
                              ).colorScheme.surface,
                              markerSelectionStrategy:
                                  CartesianSelectionStrategy(
                                    snapToClosest: true,
                                  ),
                              tooltipBuilder:
                                  (context, dataPoints, dataColors) {
                                    return _PortfolioGrowthChartTooltip(
                                      dataPoints: dataPoints,
                                      coins: _selectedCoins,
                                    );
                                  },
                              // Use the domain of the beginning of the period
                              domainExtent: ChartExtent.withBounds(
                                min: session != null
                                    ? window.points.first.x
                                    : window.startMs,
                                max: session != null
                                    ? window.points.last.x
                                    : window.endMs,
                              ),
                            )),
                ),
                if (session == null && error == null && isChartLoading)
                  Container(
                    clipBehavior: Clip.none,
                    child: const LinearProgressIndicator(
                      semanticsLabel: 'Linear progress indicator',
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _reload(Duration period) {
    final user = context.read<AuthBloc>().state.currentUser;
    if (user == null) return;
    context.read<PortfolioGrowthBloc>().add(
      PortfolioGrowthLoadRequested(
        coins: _selectedCoins,
        fiatCoinId: 'USDT',
        walletId: user.wallet.id,
        selectedPeriod: period,
      ),
    );
  }

  void _showSpecificCoin(String? coinId) {
    final currentWallet = context.read<AuthBloc>().state.currentUser?.wallet;
    final coin = coinId == null
        ? null
        : widget.initialCoins.firstWhere((coin) => coin.abbr == coinId);
    final newCoins = coin == null ? widget.initialCoins : [coin];

    final walletId = currentWallet!.id;
    context.read<PortfolioGrowthBloc>().add(
      PortfolioGrowthPeriodChanged(
        selectedPeriod: context
            .read<PortfolioGrowthBloc>()
            .state
            .selectedPeriod,
        coins: newCoins,
        walletId: walletId,
      ),
    );

    setState(() => _filter = coin);
  }
}

class _PortfolioGrowthChartTooltip extends StatelessWidget {
  final List<ChartData> dataPoints;
  final List<Coin> coins;
  // final Color backgroundColor;

  const _PortfolioGrowthChartTooltip({
    required this.dataPoints,
    required this.coins,
    // required this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      dataPoints.first.x.toInt(),
    );
    final isSingleCoinSelected = coins.length == 1;

    return ChartTooltipContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            DateFormat('MMMM d, y HH:mm:ss').format(date),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          if (dataPoints.length > 1 || isSingleCoinSelected)
            ...dataPoints.asMap().entries.map((entry) {
              int index = entry.key;
              ChartData data = entry.value;
              Coin coin = coins[index];
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AssetIcon.ofTicker(coin.abbr, size: 16),
                      const SizedBox(width: 4),
                      Text(
                        abbr2Ticker(coin.abbr),
                        style: Theme.of(context).textTheme.bodyMedium!,
                      ),
                      const SizedBox(width: 16),
                    ],
                  ),
                  Text(
                    formatAmt(data.y),
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              );
            })
          else
            Text(
              NumberFormat.currency(
                symbol: '\$',
                decimalDigits: 2,
              ).format(dataPoints.first.y),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
        ],
      ),
    );
  }
}

class SessionCoverage extends StatelessWidget {
  const SessionCoverage({
    super.key,
    required this.first,
    required this.daily,
    required this.cached,
    required this.missing,
    required this.observations,
  });
  final DateTime? first;
  final bool daily;
  final bool cached;
  final List<String> missing;
  final SessionPortfolio observations;

  @override
  Widget build(BuildContext context) {
    final title = daily
        ? (cached
              ? 'Saved 00:00 UTC snapshot + session'
              : '00:00 UTC snapshot + session')
        : first == null
        ? 'Session'
        : 'Session since ${DateFormat("HH:mm:ss").format(first!)}';
    if (missing.isEmpty) return Text(title);
    return InkWell(
      onTap: () => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Excluded from this comparison'),
          content: SingleChildScrollView(
            child: Text(
              missing
                  .map(
                    (key) =>
                        '$key - ${daily && observations.reason(key) == 'waiting for a comparable reading' ? 'missing matching daily or session value' : observations.reason(key)}',
                  )
                  .join('\n'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          '$title  |  Partial - ${missing.length} excluded (details)',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Theme.of(context).colorScheme.primary),
        ),
      ),
    );
  }
}
