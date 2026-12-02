import 'package:web_dex/bloc/cex_market_data/profit_loss/models/profit_loss.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/models/fiat_value.dart';
import 'package:web_dex/bloc/cex_market_data/profit_loss/profit_loss_repository.dart';
import 'package:web_dex/model/coin.dart';

class InvestmentRepository {
  InvestmentRepository({required ProfitLossRepository profitLossRepository})
    : _profitLossRepository = profitLossRepository;

  final ProfitLossRepository _profitLossRepository;

  // TODO: Create a balance repository to fetch the current balance for a coin
  // and also calculate its fiat value

  /// Calculates the total investment for all coins.
  /// [walletId] is the wallet ID associated with the profit/loss data.
  /// [coins] is the list of coins to calculate the investment for.
  ///
  /// Returns the [FiatValue] of the total investment.
  Future<FiatValue> calculateTotalInvestment(
    String walletId,
    List<Coin> coins,
  ) async {
    final histories = await Future.wait(
      coins.map(
        (coin) =>
            _profitLossRepository.getProfitLoss(coin.id, 'USDT', walletId),
      ),
    );
    return investmentFromHistories(histories);
  }

  static FiatValue investmentFromHistories(
    Iterable<List<ProfitLoss>> histories,
  ) {
    var total = 0.0;
    for (final history in histories) {
      for (final row in history) {
        if (row.myBalanceChange > 0)
          total += row.myBalanceChange * row.fiatPrice.value;
      }
    }
    return FiatValue.usd(total);
  }
}
