import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/common/screen.dart' show updateScreenType;
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/auth_bloc/auth_bloc.dart';
import 'package:web_dex/bloc/taker_form/taker_bloc.dart';
import 'package:web_dex/blocs/maker_form_bloc.dart';
import 'package:web_dex/blocs/orderbook_bloc.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/network_operations.dart'
    show MarketBotActive, SecondaryMarketUnavailable;
import 'package:web_dex/views/dex/trading_network_selector.dart';

class _Auth extends Mock implements AuthBloc {}

class _SignedIn extends Mock implements AuthBlocState {}

class _Maker extends Mock implements MakerFormBloc {}

class _Taker extends Mock implements TakerBloc {}

class _Book extends Mock implements OrderbookBloc {}

void main() {
  test(
    'manual submission pins its reviewed market until the engine replies',
    () async {
      final session = DexNetworkSession()..transition = (_) async {};
      final reviewed = session.generation;
      final pending = Completer<int>();
      final order = session.submitReviewed(reviewed, () => pending.future);
      await expectLater(session.select(DexNetwork.gleec), throwsStateError);
      pending.complete(1);
      expect(await order, 1);
      await session.select(DexNetwork.gleec);
      await session.select(DexNetwork.komodo);
      var calls = 0;
      await expectLater(
        session.submitReviewed(reviewed, () async => ++calls),
        throwsStateError,
      );
      expect(calls, 0);
      await expectLater(
        session.submitReviewed<void>(
          session.generation,
          () async => throw StateError('engine error'),
        ),
        throwsStateError,
      );
      await session.select(DexNetwork.gleec);
      session.dispose();
    },
  );

  testWidgets('network controls are centered on the desktop form column', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final session = DexNetworkSession();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            updateScreenType(context);
            return Scaffold(
              body: TradingNetworkSelector(
                session: session,
                form: const SizedBox.expand(),
              ),
            );
          },
        ),
      ),
    );
    expect(find.text('DEX network'), findsNothing);
    expect(find.textContaining('TESTNET DOC'), findsNothing);
    expect(find.textContaining('Stop the bot'), findsNothing);
    Rect button(String name) => tester.getRect(
      find
          .ancestor(
            of: find.text(name),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.selected != null,
            ),
          )
          .first,
    );
    final first = button('Komodo 8762');
    final last = button('GLEEC 6133');
    expect((first.left + last.right) / 2, closeTo(400, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });
  for (final signedIn in [false, true]) {
    testWidgets(
      'same form serves both networks and old book is reset (signed in: $signedIn)',
      (tester) async {
        final auth = _Auth(),
            maker = _Maker(),
            taker = _Taker(),
            book = _Book();
        final session = DexNetworkSession()..parallel = true;
        final signedInState = _SignedIn();
        when(() => signedInState.isSignedIn).thenReturn(true);
        when(() => signedInState.isLoading).thenReturn(false);
        when(
          () => auth.state,
        ).thenReturn(signedIn ? signedInState : AuthBlocState.initial());
        when(() => book.resetNetwork()).thenAnswer((_) async {});
        session.transition = (_) async {};
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<AuthBloc>.value(value: auth),
              RepositoryProvider<MakerFormBloc>.value(value: maker),
              RepositoryProvider<TakerBloc>.value(value: taker),
              RepositoryProvider<OrderbookBloc>.value(value: book),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: TradingNetworkSelector(
                  session: session,
                  form: const Text('existing form'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('GLEEC 6133'));
        await tester.pumpAndSettle();
        expect(session.network, DexNetwork.gleec);
        expect(find.text('existing form'), findsOneWidget);
        verify(() => book.resetNetwork()).called(1);
        verify(() => maker.clear()).called(1);
        await tester.tap(find.text('Komodo 8762'));
        await tester.pumpAndSettle();
        expect(session.network, DexNetwork.komodo);
        expect(find.text('existing form'), findsOneWidget);
        verify(() => maker.clear()).called(1);
        verify(() => book.resetNetwork()).called(1);
        session.transition = (_) async {
          if (signedIn) throw MarketBotActive();
          throw const SecondaryMarketUnavailable();
        };
        await tester.tap(find.text('GLEEC 6133'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            signedIn ? 'Stop the bot' : 'GLEEC 6133 is unavailable',
          ),
          findsOneWidget,
        );
        expect(session.network, DexNetwork.komodo);
        expect(session.ready, isTrue);
        verifyNever(() => maker.clear());
        verifyNever(() => book.resetNetwork());
        await tester.pumpWidget(const SizedBox.shrink());
        session.dispose();
      },
    );
  }
  testWidgets(
    'login in progress blocks network change without invoking backend',
    (tester) async {
      final auth = _Auth(), session = DexNetworkSession();
      var calls = 0;
      when(() => auth.state).thenReturn(AuthBlocState.loading());
      session.transition = (_) async {
        calls++;
      };
      await tester.pumpWidget(
        RepositoryProvider<AuthBloc>.value(
          value: auth,
          child: MaterialApp(
            home: Scaffold(
              body: TradingNetworkSelector(
                session: session,
                form: const Text('existing form'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('GLEEC 6133'));
      await tester.pump();
      expect(calls, 0);
      expect(session.network, DexNetwork.komodo);
      expect(find.textContaining('finish connecting'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
    },
  );
}
