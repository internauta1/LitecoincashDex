import 'package:equatable/equatable.dart';
import 'package:komodo_persistence_layer/komodo_persistence_layer.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';

/// Cache for profit/loss data.
///
/// This class is used to store profit/loss data in a Hive box.
class ProfitLossCache extends Equatable
    implements ObjectWithPrimaryKey<String> {
  const ProfitLossCache({
    required this.coinId,
    required this.fiatCoinId,
    required this.lastUpdated,
    required this.profitLosses,
    required this.walletId,
    required this.isHdWallet,
  });

  /// The komodo coin abbreviation from the coins repository (e.g. BTC, KMD, etc.).
  final String coinId;

  /// The id of the stable coin that [coinId] is converted to (e.g. USDT, USD, etc.).
  /// This can be any coinId, but the intention is to use a stable coin to
  /// represent the fiat value of the coin in the profit/loss calculation.
  final String fiatCoinId;

  /// The wallet ID associated with the profit/loss data.
  final String walletId;

  /// Whether the wallet is an HD wallet. Same [walletId] can be used for both
  /// HD and non-HD wallets, but the profit/loss data will be different.
  final bool isHdWallet;

  /// The timestamp of the last update in seconds since epoch.
  /// (e.g. [DateTime.now().millisecondsSinceEpoch ~/ 1000])
  final DateTime lastUpdated;

  /// The list of [ProfitLoss] data.
  final List<ProfitLoss> profitLosses;

  bool matchesRecentChart(
    String asset,
    String fiat,
    String owner,
    bool hd,
    DateTime now,
  ) =>
      profitLosses.isNotEmpty &&
      matchesRecentHistory(asset, fiat, owner, hd, now);

  /// A confirmed empty history is valid for totals, but has no points to plot.
  bool matchesRecentHistory(
    String asset,
    String fiat,
    String owner,
    bool hd,
    DateTime now,
  ) =>
      coinId == asset &&
      fiatCoinId == fiat &&
      walletId == owner &&
      isHdWallet == hd &&
      !lastUpdated.isAfter(now) &&
      now.difference(lastUpdated) <= const Duration(days: 1) &&
      profitLosses.every(
        (item) =>
            item.coin == asset &&
            item.profitLoss.isFinite &&
            item.myBalanceChange.isFinite &&
            item.fiatPrice.value.isFinite &&
            item.fiatPrice.value > 0 &&
            !item.timestamp.isAfter(now),
      );

  @override
  String get primaryKey => getPrimaryKey(
    coinId: coinId,
    fiatCurrency: fiatCoinId,
    walletId: walletId,
    isHdWallet: isHdWallet,
  );

  static String getPrimaryKey({
    required String coinId,
    required String fiatCurrency,
    required String walletId,
    required bool isHdWallet,
  }) =>
      // Earlier cached results used the first purchase price for every lot.
      'fifo2-$coinId-$fiatCurrency-$walletId-$isHdWallet';

  @override
  List<Object?> get props => [coinId, fiatCoinId, lastUpdated, profitLosses];
}
