import 'dart:async';

import 'package:app_theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart' show UiSpinner;
import 'package:mocktail/mocktail.dart';
import 'package:rational/rational.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/common/screen.dart';
import 'package:web_dex/model/swap.dart';
import 'package:web_dex/views/dex/entities_list/common/dex_empty_list.dart';
import 'package:web_dex/views/dex/entities_list/common/dex_error_message.dart';
import 'package:web_dex/views/dex/entities_list/history/history_list.dart';

class _Market extends Mock implements TradingEntitiesBloc {}

class _Coins extends Mock implements CoinsRepo {}

Swap _swap(int i, {bool completed = true}) => Swap.fromJson({
  'uuid': 'synthetic-$i',
  'maker_coin': 'LCC',
  'taker_coin': 'LTC',
  'maker_amount': '1',
  'taker_amount': '1',
  'events': [
    if (completed)
      {
        'event': {'type': 'Finished'},
        'timestamp': 1,
      },
  ],
  'success_events': ['Finished'],
  'error_events': [],
});

void main() {
  testWidgets(
    'open history immediately, filter, clear on session change and recover',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final market = _Market();
      final coins = _Coins();
      final updates = StreamController<List<Swap>>.broadcast();
      addTearDown(updates.close);
      var swaps = [
        for (var i = 0; i < 62; i++) _swap(i),
        _swap(62, completed: false),
      ];
      var status = MarketReadStatus.ready;
      when(() => market.historyStatus).thenAnswer((_) => status);
      when(() => market.swaps).thenAnswer((_) => swaps);
      when(() => market.outSwaps).thenAnswer((_) => updates.stream);
      when(
        () => market.outRecoveryStatuses,
      ).thenAnswer((_) => const Stream.empty());
      when(
        () => market.recoveryStatusFor(any()),
      ).thenReturn(RecoverySubmissionStatus.idle);
      when(() => market.canRecoverSwap(any())).thenReturn(false);
      when(
        () => market.getPriceFromAmount(Rational.one, Rational.one),
      ).thenReturn(1);
      when(() => market.getTypeString(any())).thenReturn('Maker');
      when(() => coins.getCoin(any())).thenReturn(null);
      const list = Key('swap-history-list-list-view');
      Widget page({bool Function(Swap)? filter}) => MaterialApp(
        theme: theme.global.dark,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              updateScreenType(context);
              return RepositoryProvider<CoinsRepo>.value(
                value: coins,
                child: RepositoryProvider<TradingEntitiesBloc>.value(
                  value: market,
                  child: HistoryList(filter: filter, onItemClick: (_) {}),
                ),
              );
            },
          ),
        ),
      );
      int? rowCount() => tester
          .widget<ListView>(find.byKey(list))
          .childrenDelegate
          .estimatedChildCount;
      await tester.pumpWidget(page());
      expect(rowCount(), 62);
      expect(
        find.byKey(const Key('swap-item-synthetic-0-desktop')),
        findsOneWidget,
      );
      expect(find.byType(UiSpinner), findsNothing);
      verifyNever(() => market.fetch());
      await tester.pumpWidget(
        page(filter: (swap) => swap.uuid == 'synthetic-4'),
      );
      expect(rowCount(), 1);
      status = MarketReadStatus.stale;
      updates.add(swaps);
      await tester.pump();
      await tester.pump();
      expect(rowCount(), 1);
      expect(find.textContaining('Retrying automatically'), findsOneWidget);
      swaps = [];
      status = MarketReadStatus.loading;
      updates.add(swaps);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(list), findsNothing);
      expect(find.byType(UiSpinner), findsOneWidget);
      await tester.pumpWidget(page());
      expect(find.byType(DexEmptyList), findsNothing);
      status = MarketReadStatus.unavailable;
      updates.add(swaps);
      await tester.pump();
      await tester.pump();
      expect(find.byType(DexErrorMessage), findsOneWidget);
      expect(find.textContaining('Retrying automatically'), findsOneWidget);
      status = MarketReadStatus.ready;
      updates.add(swaps);
      await tester.pump();
      await tester.pump();
      expect(find.byType(DexEmptyList), findsOneWidget);
      if (const bool.fromEnvironment('LCC_NEXT_ISOLATED')) {
        expect(
          find.textContaining('Other profiles are separate'),
          findsOneWidget,
        );
      }
      await tester.pumpWidget(const SizedBox());
      expect(updates.hasListener, isFalse);
      await tester.pumpWidget(page());
      expect(find.byType(DexEmptyList), findsOneWidget);
    },
  );
}
