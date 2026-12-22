import 'dart:async';

import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/bloc/coins_bloc/coins_bloc.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/views/wallet/coins_manager/coins_manager_list_item.dart';
import 'package:web_dex/views/wallet/wallet_page/wallet_main/wallet_asset_filter.dart';

import '../test_units/tests/utils/test_util.dart';

class _CoinsBloc extends Mock implements CoinsBloc {}

void main() {
  test(
    '49 saved rows survive 39 unavailable activations without changing spendable assets',
    () {
      final catalogue = {
        for (var i = 0; i < 49; i++)
          'C$i': setCoin(coinAbbr: 'C$i').copyWith(state: CoinState.inactive),
      };
      final active = {
        for (var i = 0; i < 10; i++)
          'C$i': catalogue['C$i']!.copyWith(state: CoinState.active),
      };
      List<Coin> rows(Iterable<String> selected) => walletAssetRows(
        catalogue: catalogue,
        wallet: active,
        selected: selected,
      );
      final all = rows(catalogue.keys);
      expect(all.length, 49);
      expect(all.where((c) => c.isSuspended), hasLength(39));
      expect(active.length, 10);
      expect(rows([]), hasLength(10));
      active['C10'] = catalogue['C10']!.copyWith(state: CoinState.active);
      expect(rows(catalogue.keys).where((c) => c.isActive), hasLength(11));
      expect(rows(catalogue.keys).where((c) => c.abbr == 'C10'), hasLength(1));
      expect(rows(['unknown', 'C11']), hasLength(12));
    },
  );

  test('only saved, allowed assets can return as offline rows', () {
    final pol = setCoin(coinAbbr: 'POL');
    final rows = walletAssetRows(
      catalogue: {
        'POL': pol,
        'H': setCoin(coinAbbr: 'H').copyWith(state: CoinState.hidden),
      },
      wallet: {
        'OLD': setCoin(coinAbbr: 'OLD').copyWith(state: CoinState.suspended),
      },
      selected: ['MATIC', 'POL', 'H', 'NOT-IN-CATALOGUE'],
    );
    expect(rows.single.abbr, 'POL');
    expect(rows.single.isSuspended, isTrue);
  });

  testWidgets('a long wallet can scroll beyond the first visible batch', (
    tester,
  ) async {
    final coins = List.generate(
      49,
      (i) => setCoin(
        coinAbbr: 'C$i',
      ).copyWith(state: i < 10 ? CoinState.active : CoinState.suspended),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              WalletAssetFilter(
                coins: coins,
                searchPhrase: '',
                hideZero: false,
                showTestCoins: false,
                changes: null,
                balanceOf: (_) => null,
                builder: (_, rows) => SliverMainAxisGroup(
                  slivers: [
                    SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, index) =>
                          SizedBox(height: 110, child: Text(rows[index].abbr)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.scrollUntilVisible(find.text('C48'), 450, maxScrolls: 20);
    await tester.pumpAndSettle();
    expect(find.text('C48').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a saved asset reflects activation, failure and recovery', (
    tester,
  ) async {
    final bloc = _CoinsBloc();
    final events = StreamController<CoinsState>.broadcast();
    addTearDown(events.close);
    final coin = setCoin(coinAbbr: 'MONA');
    final other = setCoin(coinAbbr: 'LTC').copyWith(state: CoinState.active);
    var state = CoinsState.initial();
    when(() => bloc.state).thenAnswer((_) => state);
    when(() => bloc.stream).thenAnswer((_) => events.stream);
    await tester.pumpWidget(
      BlocProvider<CoinsBloc>.value(
        value: bloc,
        child: MaterialApp(
          home: Scaffold(
            body: SelectedAssetStatus(
              assetId: coin.id.id,
              child: const Text('MONA'),
            ),
          ),
        ),
      ),
    );
    Future<void> update(CoinState? status) async {
      state = state.copyWith(
        walletCoins: {
          other.id.id: other,
          if (status != null) coin.id.id: coin.copyWith(state: status),
        },
      );
      events.add(state);
      await tester.pump();
      await tester.pump();
      expect(find.text('MONA'), findsOneWidget);
    }

    final unavailable = find.text(LocaleKeys.privateKeyExportUnavailableBadge);
    expect(unavailable, findsOneWidget);
    await update(CoinState.activating);
    expect(find.text(LocaleKeys.inProgress), findsOneWidget);
    await update(null);
    expect(unavailable, findsOneWidget);
    await update(CoinState.suspended);
    expect(unavailable, findsOneWidget);
    await update(CoinState.active);
    expect(find.byKey(ValueKey('asset-status-${coin.id.id}')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(events.hasListener, isFalse);
  });

  testWidgets(
    '49 assets, only confirmed zero balances are hidden and updates stay live',
    (tester) async {
      final changes = StreamController<Coin>.broadcast();
      addTearDown(changes.close);
      final coins = List.generate(
        49,
        (i) => setCoin(coinAbbr: 'C$i').copyWith(state: CoinState.active),
      );
      final totals = <String, Decimal?>{
        for (final (i, coin) in coins.indexed)
          coin.abbr: i < 10 ? Decimal.one : Decimal.zero,
      };
      late List<Coin> shown;
      var showAll = false;
      Widget page(bool hideZero, {String query = '', bool testCoins = true}) =>
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  WalletAssetFilter(
                    coins: coins,
                    searchPhrase: query,
                    hideZero: hideZero,
                    showTestCoins: testCoins,
                    onShowAll: () => showAll = true,
                    changes: changes.stream,
                    balanceOf: (coin) => totals[coin.abbr],
                    builder: (_, visible) {
                      shown = visible;
                      return const SliverToBoxAdapter(child: SizedBox());
                    },
                  ),
                ],
              ),
            ),
          );

      await tester.pumpWidget(page(true));
      expect(shown, hasLength(10));
      expect(find.textContaining('10 / 49'), findsOneWidget);
      await tester.tap(find.byKey(const Key('wallet-show-all')));
      expect(showAll, isTrue);
      await tester.pumpWidget(page(true, query: 'C48'));
      expect(shown.single, coins.last);
      await tester.pumpWidget(page(true));
      expect(changes.hasListener, isTrue);
      Future<void> update(int i, Decimal? amount) async {
        totals[coins[i].abbr] = amount;
        changes.add(coins[i]);
        await tester.pump();
        await tester.pump();
      }

      await update(10, null);
      expect(shown, contains(coins[10]));
      await update(10, Decimal.zero);
      expect(shown, hasLength(10));
      await update(10, Decimal.parse('0.00000001'));
      expect(shown, hasLength(11));
      await update(0, Decimal.zero);
      expect(shown, hasLength(10));
      expect(shown, isNot(contains(coins.first)));
      await tester.pumpWidget(page(false));
      expect(shown, hasLength(49));
      expect(changes.hasListener, isFalse);
      expect(find.textContaining(' / 49'), findsNothing);
      coins[48] = coins.last.copyWith(isTestCoin: true);
      await tester.pumpWidget(page(false, testCoins: false));
      expect(shown, hasLength(48));
      await tester.pumpWidget(page(false, query: '  c48  '));
      expect(shown.single, coins.last);
      coins[48] = coins.last.copyWith(state: CoinState.activating);
      await tester.pumpWidget(page(true, query: 'C48'));
      expect(shown.single, coins.last);
      coins[48] = coins.last.copyWith(state: CoinState.suspended);
      await tester.pumpWidget(page(true));
      expect(shown, contains(coins.last));
      await tester.pumpWidget(const SizedBox());
      expect(changes.hasListener, isFalse);
    },
  );
}
