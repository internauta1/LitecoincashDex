import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';

import 'package:web_dex/services/dex_network/network_session.dart';

class DexEmptyList extends StatelessWidget {
  const DexEmptyList({super.key, this.testProfileItem});

  final String? testProfileItem;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 70, 12, 70),
      alignment: Alignment.topCenter,
      child: Text(
        const bool.fromEnvironment('LCC_NEXT_ISOLATED') && testProfileItem != null
            ? 'No $testProfileItem in this test profile on ${DexNetworkSession.instance.marketName}. '
              'Other profiles are separate.'
            : LocaleKeys.listIsEmpty.tr(),
        textAlign: TextAlign.center,
      ),
    );
  }
}
