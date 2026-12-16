import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_bot/market_maker_bot_bloc.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/trade_pair.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/model/wallet.dart';
import 'package:web_dex/services/dex_network/network_session.dart';

/// Bind the user's Start action to exactly the visible pairs and network.
Future<void> confirmBotStart(BuildContext context, List<TradePair> rows) async {
  final bloc = context.read<MarketMakerBotBloc>();
  if (!originalBotEnabled) {
    bloc.add(const MarketMakerBotStartRequested());
    return;
  }
  final session = DexNetworkSession.instance;
  final version = session.generation;
  final network = session.network;
  final wallet = bloc.captureWalletSession();
  final trading = context.read<TradingStatusBloc>();
  final auth = context.read<AuthBloc>();
  final coins = context.read<CoinsRepo>();
  final pairs = rows
      .map((row) => row.config)
      .where((p) => p.enable)
      .toList(growable: false);
  bool allowed() {
    if (auth.isClosed ||
        trading.isClosed ||
        bloc.isClosed ||
        wallet == null ||
        pairs.isEmpty ||
        session.network != network ||
        !session.canSubmit(version) ||
        wallet != bloc.captureWalletSession())
      return false;
    final user = auth.state.currentUser;
    if (user == null ||
        !user.walletId.isHd ||
        user.wallet.isHW ||
        user.walletId.compoundId != wallet.walletId ||
        auth.state.isLoading)
      return false;
    for (final pair in pairs) {
      final sell = coins.getCoin(pair.baseCoinId),
          buy = coins.getCoin(pair.relCoinId);
      if (sell == null ||
          buy == null ||
          sell.walletOnly ||
          buy.walletOnly ||
          !trading.state.canTradeAssets([sell.id, buy.id]))
        return false;
    }
    return true;
  }

  void unavailable() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Check the HD wallet, enabled trading pairs and network before starting.',
        ),
      ),
    );
  }

  if (!allowed()) {
    unavailable();
    return;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Start trading on ${session.marketName}?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final pair in pairs)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  '${pair.baseCoinId} / ${pair.relCoinId}   ·   ${((pair.minVolume?.value ?? 0) * 100).toStringAsFixed(2)}–${((pair.maxVolume?.value ?? 0) * 100).toStringAsFixed(2)}% per trade   ·   ${(((double.tryParse(pair.spread) ?? 1) - 1) * 100).toStringAsFixed(2)}% margin',
                ),
              ),
            const Text(
              'The original bot can place and replace real orders automatically. Stopping cancels its open orders. Completed trades cannot be reversed.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Start'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return;
  if (!allowed()) {
    unavailable();
    return;
  }
  bloc.add(MarketMakerBotStartRequested(pairs: pairs, allowed: allowed));
}
