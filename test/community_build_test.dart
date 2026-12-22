import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_framework/komodo_defi_framework.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/app_config/app_config.dart' show appTitle;
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/services/community_build.dart';

void main() {
  const isolated = bool.fromEnvironment('LCC_NEXT_ISOLATED');
  const expectedPort = isolated ? 17993 : 17883;
  test('the disposable window is distinguishable from the installed wallet', () {
    if (isolated && const bool.fromEnvironment('LCC_NEXT_WALLET_ONLY_TEST')) {
      expect(appTitle, 'LCC DEX | TEST 17993 | Read-only markets');
      expect(disabledTradingMessage('policy'), 'Read-only test mode');
    } else if (!isolated) {
      expect(appTitle, 'LCC DEX | Litecoin Cash DEX');
      expect(disabledTradingMessage('policy'), 'policy');
    }
  });
  test(
    'legacy 8762 uses a local RPC on the correct profile port ($expectedPort)',
    () {
      expect(kDefaultNetId, 8762);
      expect(kWindows8762Release, isTrue);
      expect(kUseLegacyKdf, isTrue);
      expect(kDefaultKdfRpcPort, expectedPort);
      final config = LocalConfig(https: true, rpcPassword: 'offline-fixture');
      expect(config.rpcUrl.toString(), 'http://127.0.0.1:$expectedPort');
      expect(validateCommunityBuild, returnsNormally);
    },
  );
}
