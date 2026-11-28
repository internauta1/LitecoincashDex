import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:app_theme/app_theme.dart';
import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart' as rpc;
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'package:web_dex/services/gleec_market.dart';
import 'package:web_dex/views/dex/gleec_market_view.dart';
import 'package:web_dex/views/dex/orderbook/orderbook_table.dart';
import 'package:web_dex/views/dex/best_orders/best_orders_panel.dart';
import 'package:web_dex/views/dex/simple/form/taker/taker_form_content.dart';

class _Market extends Mock implements GleecMarket {}

class _Coins extends Mock implements CoinsRepo {}

class _Trading extends Mock implements TradingStatusBloc {}

void main() {
  testWidgets(
    'slow market is explicit and late data recovers without duplicate RPC',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1050, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final coins = _Coins(), market = _Market(), policy = _Trading();
      when(() => coins.getCoin(any())).thenReturn(null);
      when(
        () => coins.getKnownCoins(excludeExcludedAssets: true),
      ).thenReturn([]);
      when(() => policy.state).thenReturn(TradingStatusLoadSuccess());
      when(() => policy.stream).thenAnswer((_) => const Stream.empty());
      final pending = Completer<rpc.OrderbookResponse>();
      when(() => market.book('LCC', 'LTC')).thenAnswer((_) => pending.future);
      await tester.pumpWidget(
        RepositoryProvider<CoinsRepo>.value(
          value: coins,
          child: BlocProvider<TradingStatusBloc>.value(
            value: policy,
            child: MaterialApp(
              theme: theme.global.dark,
              home: const Scaffold(body: SizedBox.shrink()),
            ),
          ),
        ),
      );
      await tester.pumpWidget(
        RepositoryProvider<CoinsRepo>.value(
          value: coins,
          child: BlocProvider<TradingStatusBloc>.value(
            value: policy,
            child: MaterialApp(
              theme: theme.global.dark,
              home: Scaffold(body: GleecMarketView(market: market)),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 21));
      expect(
        find.textContaining('Market response is taking longer'),
        findsOneWidget,
      );
      verify(() => market.book('LCC', 'LTC')).called(1);
      pending.complete(
        rpc.OrderbookResponse(
          mmrpc: '2.0',
          base: 'LCC',
          rel: 'LTC',
          asks: [],
          bids: [],
          numAsks: 0,
          numBids: 0,
          timestamp: 1,
        ),
      );
      await tester.pump();
      expect(
        find.textContaining('Market response is taking longer'),
        findsNothing,
      );
      expect(find.byType(OrderbookTable), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final width in [1050.0, 480.0]) {
    testWidgets(
      '6133 shares the swap form, book and Best Orders at width $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 950));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final coins = _Coins(), market = _Market(), policy = _Trading();
        when(() => coins.getCoin(any())).thenReturn(null);
        when(
          () => coins.getKnownCoins(excludeExcludedAssets: true),
        ).thenReturn([]);
        when(() => policy.state).thenReturn(TradingStatusLoadSuccess());
        when(() => policy.stream).thenAnswer((_) => const Stream.empty());
        when(() => market.book('LCC', 'LTC')).thenAnswer(
          (_) async => rpc.OrderbookResponse(
            mmrpc: '2.0',
            base: 'LCC',
            rel: 'LTC',
            asks: [],
            numAsks: 0,
            numBids: 1,
            timestamp: 1,
            bids: [
              rpc.OrderInfo(
                uuid: 'bid',
                price: rpc.NumericValue(
                  decimal: '0.000020365432080155638406919235904',
                ),
                baseMaxVolume: rpc.NumericValue(
                  decimal: '4405.815419288795463',
                ),
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          RepositoryProvider<CoinsRepo>.value(
            value: coins,
            child: BlocProvider<TradingStatusBloc>.value(
              value: policy,
              child: MaterialApp(
                theme: theme.global.dark,
                home: Scaffold(body: GleecMarketView(market: market)),
              ),
            ),
          ),
        );
        await tester.pump();
        final form = find.byType(SwapFormPlate),
            book = find.byType(OrderbookTable);
        expect(form, findsOneWidget);
        expect(book, findsOneWidget);
        if (width >= 700) {
          expect(
            tester.getCenter(form).dx,
            lessThan(tester.getCenter(book).dx),
          );
        } else {
          expect(
            tester.getCenter(form).dy,
            lessThan(tester.getCenter(book).dy),
          );
        }
        expect(find.text('0.00002037'), findsWidgets);
        expect(find.textContaining('4320801556384069'), findsNothing);
        await tester.tap(find.text('Maker order'));
        await tester.pump();
        expect(find.text('Price (LTC per LCC)'), findsOneWidget);
        await tester.ensureVisible(find.text('Best Orders'));
        await tester.tap(find.text('Best Orders'));
        await tester.pump();
        expect(find.byType(BestOrdersPanel), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
