import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/taker_form/taker_bloc.dart';
import 'package:web_dex/bloc/taker_form/taker_event.dart';
import 'package:web_dex/blocs/maker_form_bloc.dart';
import 'package:web_dex/blocs/orderbook_bloc.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/network_operations.dart'
    show MarketBotActive, SecondaryMarketUnavailable;
import 'common/dex_text_button.dart';
import 'package:web_dex/common/screen.dart' show isMobile;

/// Both networks use exactly the existing Maker/Taker form and its validators.
class TradingNetworkSelector extends StatefulWidget {
  const TradingNetworkSelector({required this.form, this.session, super.key});
  final Widget form;
  final DexNetworkSession? session;
  @override
  State<TradingNetworkSelector> createState() => _TradingNetworkSelectorState();
}

class _TradingNetworkSelectorState extends State<TradingNetworkSelector> {
  late final session = widget.session ?? DexNetworkSession.instance;
  bool preparing = false;
  Future<void> select(DexNetwork target) async {
    if (preparing ||
        session.switching ||
        (target == session.network && session.ready))
      return;
    final auth = context.read<AuthBloc>().state;
    if ((!session.parallel && auth.isSignedIn) || auth.isLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            auth.isLoading
                ? 'Please wait for the wallet to finish connecting.'
                : 'Log out before changing the trading network. Complete pending swaps first.',
          ),
        ),
      );
      return;
    }
    setState(() => preparing = true);
    final orderbook = context.read<OrderbookBloc>();
    final maker = context.read<MakerFormBloc>();
    final taker = context.read<TakerBloc>();
    try {
      // A refused parallel switch must leave the order and book intact.
      if (session.parallel) await session.select(target);
      await orderbook.resetNetwork();
      maker.clear();
      taker.add(TakerClear());
      if (!session.parallel) await session.select(target);
    } on MarketBotActive catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    } on SecondaryMarketUnavailable {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('GLEEC 6133 is unavailable.')),
        );
      }
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Network change could not complete. Please retry.'),
          ),
        );
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final controls = Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final entry in {
            DexNetwork.komodo: 'Komodo 8762',
            DexNetwork.gleec: 'GLEEC 6133',
          }.entries)
            Semantics(
              button: true,
              selected: session.network == entry.key,
              child: DexTextButton(
                text: entry.value,
                isActive: session.network == entry.key,
                onTap: () => select(entry.key),
              ),
            ),
        ],
      );
      return Column(
        children: [
          if (isMobile)
            Center(child: controls)
          else
            Row(
              children: [
                const Spacer(),
                Expanded(flex: 6, child: Center(child: controls)),
                const Spacer(flex: 5),
              ],
            ),
          const SizedBox(height: 8),
          Expanded(
            child: preparing || session.switching
                ? const Center(child: CircularProgressIndicator())
                : KeyedSubtree(
                    key: ValueKey('network-${session.generation}'),
                    child: widget.form,
                  ),
          ),
        ],
      );
    },
  );
}
