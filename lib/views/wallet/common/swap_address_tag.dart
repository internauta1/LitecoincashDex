import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/common/screen.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/services/dex_network/market_address.dart';
import 'package:web_dex/services/dex_network/network_session.dart';

class SwapAddressTag extends StatelessWidget {
  const SwapAddressTag({
    super.key,
    required this.address,
    required this.ticker,
  });

  final PubkeyInfo address;
  final String ticker;

  @override
  Widget build(BuildContext context) {
    // TODO: Refactor to use "DexPill" component from the SDK UI library (not yet created)
    final scoped =
        DexNetworkSession.instance.parallel &&
        supportsMarketAddresses(ticker) &&
        address.derivationPath != null;
    final network = scoped
        ? marketForAddress(ticker, address.derivationPath)
        : null;
    return (scoped ? network != null : address.isActiveForSwap)
        ? Padding(
            padding: EdgeInsets.only(left: isMobile ? 4 : 8),
            child: Container(
              padding: EdgeInsets.symmetric(
                vertical: isMobile ? 6 : 8,
                horizontal: isMobile ? 8 : 12.0,
              ),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.tertiary,
                borderRadius: BorderRadius.circular(16.0),
              ),
              child: Text(
                network == null
                    ? LocaleKeys.swapAddress.tr()
                    : 'Swap ${network.netId}',
                style: TextStyle(fontSize: isMobile ? 9 : 12),
              ),
            ),
          )
        : const SizedBox.shrink();
  }
}
