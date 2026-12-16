import 'package:web_dex/bloc/cex_market_data/common/chart_period.dart';
import 'history_notice.dart';
import 'package:dragon_charts_flutter/dragon_charts_flutter.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_ui/komodo_ui.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_bloc.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/shared/utils/utils.dart';
import 'package:web_dex/views/wallet/wallet_page/charts/coin_prices_chart.dart';

class PortfolioProfitLossChart extends StatefulWidget {
  const PortfolioProfitLossChart({super.key, required this.initialCoins});

  final List<Coin> initialCoins;

  @override
  State<PortfolioProfitLossChart> createState() =>
      PortfolioProfitLossChartState();
}

class PortfolioProfitLossChartState extends State<PortfolioProfitLossChart> {
  late List<Coin> _selectedCoins = widget.initialCoins;

  Coin? get _singleCoinOrNull => _selectedCoins.singleOrNull;

  bool get _isSingleCoinSelected => _selectedCoins.length == 1;

  // Determines if the chart is shown in the wallet overview or on a
  // coin's page. Consider changing this to a widget parameter if needed.
  bool get _isCoinPage => widget.initialCoins.length == 1;

  @override
  void didUpdateWidget(PortfolioProfitLossChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    // TODO: Handle this. And for other charts. This
  }

  String? get walletId =>
      RepositoryProvider.of<AuthBloc>(context).state.currentUser?.walletId.name;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ProfitLossBloc, ProfitLossState>(
      builder: (BuildContext context, ProfitLossState state) {
        if (state is ProfitLossLoadFailure && state.issues.isNotEmpty) {
          return HistoryNotice(
            issues: state.issues,
            profit: true,
            hasResponses: state.hasResponses,
            retry: () => _reload(state.selectedPeriod),
          );
        }
        if (state is ProfitLossLoadFailure) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Transaction history is unavailable. Try again later.',
                  key: Key('profit-history-error'),
                ),
                TextButton(
                  onPressed: () => _reload(state.selectedPeriod),
                  child: const Text('Retry'),
                ),
              ],
            ),
          );
        }

        if (state is PortfolioProfitLossChartLoadInProgress ||
            state is ProfitLossInitial) {
          return const Center(child: CircularProgressIndicator());
        }
        if (state is PortfolioProfitLossChartUnsupported) {
          return const Center(
            child: Text('Portfolio history is not supported for this asset.'),
          );
        }
        final (dateAxisLabelCount, dateAxisLabelFormat) =
            PriceChartPage.dateAxisLabelCountFormat(state.selectedPeriod);
        final isSuccess = state is PortfolioProfitLossChartLoadSuccess;
        final isUpdating = isSuccess && state.isUpdating;
        final window = ChartPeriod(
          isSuccess ? state.profitLossChart : const [],
          state.selectedPeriod,
          end: DateTime.now(),
          realized: true,
        );
        final chartData = window.points
            .map((p) => ChartData(x: p.x, y: p.y))
            .toList();
        final basis = isSuccess ? window.realizedBasis(state.costs) : null;
        final realized = isSuccess ? window.realizedReturn(state.costs) : null;
        final inactive =
            isSuccess &&
            state.missingAssets.isEmpty &&
            window.hasNoRealizedActivity(state.costs);
        final totalValue = window.change ?? double.nan;
        // Render the same change shown in the header, relative to the opening ledger.
        final opening = chartData.isEmpty ? 0.0 : chartData.first.y;
        final changes = chartData
            .map((p) => ChartData(x: p.x, y: p.y - opening))
            .toList();
        final flat = changes.isNotEmpty && changes.every((p) => p.y == 0);

        final hasValidTotal = totalValue.isFinite;
        final formattedValue = hasValidTotal
            ? '${totalValue >= 0 ? '+' : '-'}${NumberFormat.currency(symbol: '\$', decimalDigits: 2).format(totalValue.abs())}'
            : '--';

        return Card(
          clipBehavior: Clip.antiAlias,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Container(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                if (state is PortfolioProfitLossChartLoadSuccess &&
                    (state.missingAssets.isNotEmpty ||
                        state.savedAssets.isNotEmpty))
                  HistoryNotice(
                    issues: state.missingAssets,
                    saved: state.savedAssets,
                    profit: true,
                    hasResponses: true,
                    hasChart: true,
                    retry: () => _reload(state.selectedPeriod),
                  ),
                MarketChartHeaderControls(
                  title: Text(
                    _singleCoinOrNull?.name == null
                        ? LocaleKeys.portfolioPerformance.tr()
                        : LocaleKeys.performance.tr(),
                  ),
                  leadingIcon: _singleCoinOrNull == null
                      ? null
                      : AssetLogo.ofId(_singleCoinOrNull!.id, size: 24),
                  leadingText: Text(formattedValue),
                  emptySelectAllowed: !_isCoinPage,
                  availableCoins: widget.initialCoins
                      .map((coin) => coin.id)
                      .toList(),
                  selectedCoinId: _singleCoinOrNull?.abbr,
                  onCoinSelected: _isCoinPage ? null : _showSpecificCoin,
                  centreAmount: totalValue,
                  percentageIncrease: inactive ? 0.0 : realized,
                  selectedPeriod: state.selectedPeriod,
                  onPeriodChanged: (selected) {
                    if (selected != null) {
                      context.read<ProfitLossBloc>().add(
                        ProfitLossPortfolioPeriodChanged(
                          selectedPeriod: selected,
                        ),
                      );
                    }
                  },
                ),
                if (isSuccess && chartData.isNotEmpty)
                  Text(
                    inactive
                        ? (state.savedAssets.isEmpty
                              ? 'No outgoing transactions in this period'
                              : 'No outgoing transactions in saved history for this period')
                        : realized == null
                        ? 'No comparable cost basis in this period'
                        : 'Estimated FIFO cost: ${NumberFormat.currency(symbol: r"$", decimalDigits: 2).format(basis!)}  |  Realized change: $formattedValue',
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                else
                  const Gap(16),
                Expanded(
                  child: isSuccess && chartData.isEmpty
                      ? const Center(
                          child: Text(
                            'No portfolio changes for this period.',
                            key: Key('profit-history-empty'),
                          ),
                        )
                      : LineChart(
                          key: ValueKey<String>(
                            'portfolio_profit_loss_chart_${state.selectedPeriod.inMilliseconds}',
                          ),
                          rangeExtent: flat
                              ? ChartExtent.withBounds(min: -0.02, max: 0.02)
                              : const ChartExtent.tight(),
                          elements: [
                            ChartDataSeries(
                              data: changes,
                              color:
                                  (_isSingleCoinSelected
                                      ? getCoinColor(_singleCoinOrNull!.abbr)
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
                                    ).format(value.abs() < 0.005 ? 0 : value)
                                  : NumberFormat.compactSimpleCurrency(
                                      locale: 'en_US',
                                    ).format(value),
                            ),
                            ChartAxisLabels(
                              isVertical: false,
                              count: dateAxisLabelCount,
                              labelBuilder: (value) {
                                return dateAxisLabelFormat.format(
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
                          markerSelectionStrategy: CartesianSelectionStrategy(
                            snapToClosest: true,
                          ),
                          tooltipBuilder: (context, dataPoints, dataColors) {
                            return _PortfolioProfitLossTooltip(
                              date: DateTime.fromMillisecondsSinceEpoch(
                                dataPoints.first.x.toInt(),
                              ),
                              portfolioValue: dataPoints.first.y,
                              selectedChartCoin: _singleCoinOrNull,
                            );
                          },
                          domainExtent: ChartExtent.withBounds(
                            min: window.startMs,
                            max: window.endMs,
                          ),
                        ),
                ),
                if (!isSuccess || isUpdating)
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
    context.read<ProfitLossBloc>().add(
      ProfitLossPortfolioChartLoadRequested(
        coins: _selectedCoins,
        fiatCoinId: 'USDT',
        walletId: user.walletId.name,
        selectedPeriod: period,
      ),
    );
  }

  void _showSpecificCoin(String? coinId) {
    final coin = coinId == null
        ? null
        : widget.initialCoins.firstWhere((coin) => coin.abbr == coinId);

    final newCoins = coin == null ? widget.initialCoins : [coin];

    context.read<ProfitLossBloc>().add(
      ProfitLossPortfolioChartLoadRequested(
        coins: newCoins,
        fiatCoinId: 'USDT',
        selectedPeriod: context.read<ProfitLossBloc>().state.selectedPeriod,
        walletId: walletId!,
      ),
    );

    setState(() => _selectedCoins = newCoins);
  }
}

class _PortfolioProfitLossTooltip extends StatelessWidget {
  const _PortfolioProfitLossTooltip({
    required this.date,
    required this.portfolioValue,
    required this.selectedChartCoin,
  });

  final DateTime date;
  final double portfolioValue;

  final Coin? selectedChartCoin;

  @override
  Widget build(BuildContext context) {
    final adjective = portfolioValue >= 0 ? '+' : '-';
    return ChartTooltipContainer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            DateFormat('MMMM d, y').format(date),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text(
            '$adjective${NumberFormat.currency(symbol: '\$', decimalDigits: 2).format(portfolioValue.abs())}',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: portfolioValue >= 0
                  ? Colors.green
                  : Theme.of(context).colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
