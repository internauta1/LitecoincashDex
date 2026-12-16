import 'package:app_theme/app_theme.dart' as app_theme;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_local_auth/komodo_defi_local_auth.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart' show KomodoDefiSdk;
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/mm2/mm2_api/mm2_api.dart';

import 'package:web_dex/model/coin.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/views/market_maker_bot/confirm_bot_start.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_bot/market_maker_bot_bloc.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_bot/market_maker_bot_repository.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/market_maker_bot_order_list_repository.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/trade_pair.dart';
import 'package:web_dex/bloc/settings/settings_repository.dart';
import 'package:web_dex/model/stored_settings.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/trade_coin_pair_config.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/trade_volume.dart';
import 'package:web_dex/mm2/mm2_api/rpc/market_maker_bot/market_maker_bot_request.dart';
import 'dart:async';

class _Auth extends Mock implements AuthBloc {}

class _Trading extends Mock implements TradingStatusBloc {}

class _Mm extends Mock implements Mm2Api {}

class _Sdk extends Mock implements KomodoDefiSdk {}

class _Repo extends Mock implements CoinsRepo {}

class _Coin extends Mock implements Coin {}

class _Asset extends Mock implements AssetId {}

class _Local extends Mock implements KomodoDefiLocalAuth {}

class _Settings extends Mock implements SettingsRepository {}

class _Orders extends Mock implements MarketMakerBotOrderListRepository {}

void main() {
  if (!originalBotEnabled) {
    test('Default build keeps the experimental bot connection off', () {
      expect(originalBotEnabled, isFalse);
    });
    return;
  }
  for (final net in DexNetwork.values) {
    testWidgets(
      'Original Start review, changed wallet, stale config, stop on $net',
      (tester) async {
        final session = DexNetworkSession.instance;
        final oldNetwork = session.network;
        final oldReserved = session.botReserved;
        addTearDown(() {
          session.network = oldNetwork;
          session.botReserved = oldReserved;
        });
        session.network = net;
        bool running = false;
        session.botReserved = () => running;
        final sent = <String>[];
        final approvals = <bool>[];
        final auth = _Auth();
        final trading = _Trading();
        final api = _Mm();
        final sdk = _Sdk();
        final repo = _Repo();
        final local = _Local();
        final settings = _Settings();
        final orders = _Orders();
        final users = StreamController<KdfUser?>.broadcast(sync: true);
        when(() => sdk.auth).thenReturn(local);
        when(() => local.watchCurrentUser()).thenAnswer((_) => users.stream);
        when(() => auth.isClosed).thenReturn(false);
        when(() => auth.stream).thenAnswer((_)=>const Stream.empty());
        when(() => trading.stream).thenAnswer((_)=>const Stream.empty());
        when(() => trading.isClosed).thenReturn(false);
        final pair = TradeCoinPairConfig(
          name: 'LCC/LTC-SEGWIT',
          baseCoinId: 'LCC',
          relCoinId: 'LTC-segwit',
          spread: '1.03',
          minVolume: TradeVolume.percentage(.1),
          maxVolume: TradeVolume.percentage(.9),
        );
        var saved = pair;
        final initial = StoredSettings.initial();
        when(() => settings.loadSettings()).thenAnswer(
          (_) async => initial.copyWith(
            marketMakerBotSettings: initial.marketMakerBotSettings.copyWith(
              isMMBotEnabled: true,
              tradeCoinPairConfigs: [saved],
            ),
          ),
        );
        registerFallbackValue(MarketMakerBotRequest(id: 0));
        when(() => api.startStopMarketMakerBot(any())).thenAnswer((inv) async {
          final r = inv.positionalArguments.single as MarketMakerBotRequest;
          approvals.add(session.reviewedHere(r.method, net) && session.botSessionValid);
          sent.add(r.method);
          running = r.method == 'start_simple_market_maker_bot';
        });
        final bot = MarketMakerBotBloc(
          MarketMakerBotRepository(api, settings),
          orders,
          sdk,
        );
        addTearDown(() async {
          await bot.close();
          await users.close();
        });
        for (final ticker in ['LCC', 'LTC-segwit']) {
          final asset = _Asset();
          final coin = _Coin();
          when(() => asset.id).thenReturn(ticker);
          when(() => coin.id).thenReturn(asset);
          when(() => coin.walletOnly).thenReturn(false);
          when(() => repo.getCoin(ticker)).thenReturn(coin);
        }
        final user = KdfUser(
          walletId: WalletId.fromName(
            'fixture',
            const AuthOptions(derivationMethod: DerivationMethod.hdWallet),
          ),
          isBip39Seed: true,
          metadata: {'has_backup': true},
        );
        users.add(user);
        when(() => auth.state).thenReturn(AuthBlocState.loggedIn(user));
        when(() => trading.state).thenReturn(TradingStatusLoadSuccess());
        await tester.pumpWidget(
          RepositoryProvider<CoinsRepo>.value(
            value: repo,
            child: MultiBlocProvider(
              providers: [
                BlocProvider<AuthBloc>.value(value: auth),
                BlocProvider<TradingStatusBloc>.value(value: trading),
                BlocProvider<MarketMakerBotBloc>.value(value: bot),
              ],
              child: MaterialApp(
                theme: app_theme.theme.currentGlobal,
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => TextButton(
                      onPressed: () =>
                          confirmBotStart(ctx, [TradePair(pair, null)]),
                      child: const Text('Review'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        Future<void> tap(String label) async {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        await tap('Review');
        expect(
          find.text('Start trading on ${session.marketName}?'),
          findsOneWidget,
        );
        await tap('Cancel');
        expect(sent, isEmpty);
        await tap('Review');
        users.add(null);
        users.add(user);
        await tap('Start');
        expect(sent, isEmpty);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tap('Review');
        saved = pair.copyWith(spread: '1.04');
        await tap('Start');
        expect(bot.state.errorMessage, contains('Pairs changed'));
        expect(sent, isEmpty);
        saved = pair;
        await tap('Review');
        await tap('Start');
        expect(sent, ['start_simple_market_maker_bot']);
        expect(bot.state.isRunning, isTrue);
        bot.add(const MarketMakerBotStopRequested());
        await tester.pumpAndSettle();
        expect(sent, [
          'start_simple_market_maker_bot',
          'stop_simple_market_maker_bot',
        ]);
        expect(bot.state.isRunning, isFalse);
        expect(approvals,[true,true]);
        verifyZeroInteractions(orders);
      },
    );
  }
}
