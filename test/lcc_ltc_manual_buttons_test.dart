import 'package:app_theme/app_theme.dart' as app_theme;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart' show AssetId;
import 'package:komodo_ui_kit/komodo_ui_kit.dart' show UiPrimaryButton;
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/system_health/system_health_bloc.dart';
import 'package:web_dex/bloc/taker_form/taker_bloc.dart';
import 'package:web_dex/bloc/taker_form/taker_event.dart';
import 'package:web_dex/bloc/taker_form/taker_state.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/blocs/maker_form_bloc.dart';
import 'package:web_dex/mm2/mm2_api/rpc/best_orders/best_orders.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/views/dex/simple/form/maker/maker_form_trade_button.dart';
import 'package:web_dex/views/dex/simple/form/taker/taker_form_content.dart'
    show TradeButton;

class _Health extends Mock implements SystemHealthBloc {}

class _Auth extends Mock implements AuthBloc {}

class _SignedIn extends Mock implements AuthBlocState {}

class _Maker extends Mock implements MakerFormBloc {}

class _Taker extends Mock implements TakerBloc {}

class _Trading extends Mock implements TradingStatusBloc {}

class _Coins extends Mock implements CoinsRepo {}

class _Asset extends Mock implements AssetId {}

class _Coin extends Mock implements Coin {}

class _Order extends Mock implements BestOrder {}

Coin _coin(String ticker) {
  final id = _Asset();
  final coin = _Coin();
  when(() => id.id).thenReturn(ticker);
  when(() => coin.id).thenReturn(id);
  when(() => coin.abbr).thenReturn(ticker);
  return coin;
}

void main() {
  setUpAll(() => registerFallbackValue(TakerFormSubmitClick()));
  for (final network in DexNetwork.values) {
    testWidgets(
      'LCC/LTC Maker and Taker respect the actual build mode on $network',
      (tester) async {
        final session = DexNetworkSession.instance;
        final previous = session.network;
        session.network = network;
        addTearDown(() => session.network = previous);
        final health = _Health();
        final auth = _Auth();
        final user = _SignedIn();
        final maker = _Maker();
        final taker = _Taker();
        final trading = _Trading();
        final coins = _Coins();
        final lcc = _coin('LCC');
        final ltc = _coin('LTC');
        final offer = _Order();
        when(() => offer.coin).thenReturn('LTC');
        when(() => coins.getCoin('LTC')).thenReturn(ltc);
        when(() => user.isSignedIn).thenReturn(true);
        when(() => auth.state).thenReturn(user);
        when(() => auth.stream).thenAnswer((_) => const Stream.empty());
        when(() => health.state).thenReturn(SystemHealthLoadSuccess(true));
        when(() => health.stream).thenAnswer((_) => const Stream.empty());
        when(() => trading.state).thenReturn(TradingStatusLoadSuccess());
        when(() => trading.stream).thenAnswer((_) => const Stream.empty());
        when(() => maker.sellCoin).thenReturn(lcc);
        when(() => maker.buyCoin).thenReturn(ltc);
        when(() => maker.outSellCoin).thenAnswer((_) => const Stream.empty());
        when(() => maker.outBuyCoin).thenAnswer((_) => const Stream.empty());
        when(() => maker.inProgress).thenReturn(false);
        when(() => maker.outInProgress).thenAnswer((_) => const Stream.empty());
        when(() => maker.validate()).thenAnswer((_) async => true);
        when(() => taker.state).thenReturn(
          TakerState.initial()
            ..sellCoin = lcc
            ..selectedOrder = offer,
        );
        when(() => taker.stream).thenAnswer((_) => const Stream.empty());
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<SystemHealthBloc>.value(value: health),
              RepositoryProvider<AuthBloc>.value(value: auth),
              RepositoryProvider<TradingStatusBloc>.value(value: trading),
              RepositoryProvider<MakerFormBloc>.value(value: maker),
              RepositoryProvider<TakerBloc>.value(value: taker),
              RepositoryProvider<CoinsRepo>.value(value: coins),
            ],
            child: MaterialApp(
              theme: app_theme.theme.currentGlobal,
              home: const Scaffold(
                body: Column(children: [MakerFormTradeButton(), TradeButton()]),
              ),
            ),
          ),
        );
        const restricted = bool.fromEnvironment('LCC_NEXT_DOC_TRIAL');
        for (final key in ['make-order-button', 'take-order-button']) {
          final finder = find.byKey(Key(key));
          final button = tester.widget<UiPrimaryButton>(finder);
          expect(button.onPressed != null, !restricted);
          expect(button.text == 'Use DOC / MARTY', restricted);
          if (!restricted) {
            await tester.tap(finder);
            await tester.pump();
          }
        }
        if (!restricted) {
          verify(() => maker.validate()).called(1);
          verify(() => maker.showConfirmation = true).called(1);
          verify(
            () => taker.add(any(that: isA<TakerFormSubmitClick>())),
          ).called(1);
        }
      },
    );
  }
}
