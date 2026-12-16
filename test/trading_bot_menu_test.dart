import 'dart:async';
import 'package:app_theme/app_theme.dart' as app_theme;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/settings/settings_bloc.dart';
import 'package:web_dex/bloc/settings/settings_state.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/model/settings/market_maker_bot_settings.dart';
import 'package:web_dex/model/main_menu_value.dart';
import 'package:web_dex/router/state/routing_state.dart';
import 'package:web_dex/views/common/main_menu/main_menu_desktop.dart';
import 'package:web_dex/views/common/main_menu/main_menu_bar_mobile.dart';

class _Settings extends Mock implements SettingsBloc {}

class _Auth extends Mock implements AuthBloc {}

class _Trading extends Mock implements TradingStatusBloc {}

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
      'bot menu follows the setting and opens its route (narrow: $narrow)',
      (tester) async {
        final settings = _Settings();
        final auth = _Auth();
        final trading = _Trading();
        final changes = StreamController<SettingsState>.broadcast();
        addTearDown(changes.close);
        final original = routingState.selectedMenu;
        addTearDown(() => routingState.selectedMenu = original);
        final initial = MarketMakerBotSettings.initial();
        const trial = bool.fromEnvironment('LCC_NEXT_DOC_TRIAL');
        expect(initial.isMMBotEnabled, trial);
        expect(initial.saveOrdersBetweenLaunches, !trial);
        expect(initial.tradeCoinPairConfigs, isEmpty);
        final bot = initial.copyWith(isMMBotEnabled: false);
        var state = SettingsState(
          themeMode: ThemeMode.dark,
          mmBotSettings: bot,
          testCoinsEnabled: false,
          weakPasswordsAllowed: false,
          hideZeroBalanceAssets: false,
          diagnosticLoggingEnabled: false,
          hideBalances: false,
        );
        when(() => settings.state).thenAnswer((_) => state);
        when(() => settings.stream).thenAnswer((_) => changes.stream);
        when(() => auth.state).thenReturn(AuthBlocState.initial());
        when(() => auth.stream).thenAnswer((_) => const Stream.empty());
        when(() => trading.state).thenReturn(TradingStatusLoadSuccess());
        when(() => trading.stream).thenAnswer((_) => const Stream.empty());
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<SettingsBloc>.value(value: settings),
              BlocProvider<AuthBloc>.value(value: auth),
              BlocProvider<TradingStatusBloc>.value(value: trading),
            ],
            child: MaterialApp(
              theme: app_theme.theme.currentGlobal,
              home: Scaffold(
                body: narrow ? MainMenuBarMobile() : MainMenuDesktop(),
              ),
            ),
          ),
        );
        final item = find.byKey(
          Key(narrow ? 'main-menu-marketMakerBot' : 'main-menu-trading-bot'),
        );
        expect(item, findsNothing);
        state = state.copyWith(
          marketMakerBotSettings: bot.copyWith(isMMBotEnabled: true),
        );
        changes.add(state);
        await tester.pump();
        await tester.pump();
        expect(item, findsOneWidget);
        await tester.tap(item);
        expect(routingState.selectedMenu, MainMenuValue.marketMakerBot);
        state = state.copyWith(marketMakerBotSettings: bot);
        changes.add(state);
        await tester.pump();
        await tester.pump();
        expect(item, findsNothing);
      },
    );
  }
}
