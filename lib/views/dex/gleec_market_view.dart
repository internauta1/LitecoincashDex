import 'dart:async';
import 'package:app_theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';
import 'package:rational/rational.dart';
import 'package:web_dex/bloc/coins_bloc/coins_repo.dart';
import 'package:web_dex/model/coin.dart';
import 'package:web_dex/model/orderbook/order.dart';
import 'package:web_dex/model/orderbook/orderbook.dart';
import 'package:web_dex/services/best_orders/best_offers.dart';
import 'package:web_dex/services/best_orders/sdk_best_offers_repository.dart';
import 'package:web_dex/services/gleec_market_unavailable.dart'
    if (dart.library.io) 'package:web_dex/services/gleec_market.dart';
import 'package:web_dex/shared/ui/ui_light_button.dart';
import 'best_orders/best_orders_panel.dart';
import 'best_orders/market_orders_tabs.dart';
import 'common/dex_text_button.dart';
import 'common/front_plate.dart';
import 'simple/form/tables/coins_table/coins_table.dart';
import 'package:web_dex/bloc/trading_status/trading_status_bloc.dart';
import 'orderbook/orderbook_table.dart';
import 'orderbook/orderbook_view.dart';
import 'simple/form/common/dex_flip_button_overlapper.dart';
import 'simple/form/common/dex_form_group_header.dart';
import 'simple/form/common/dex_info_container.dart';
import 'simple/form/exchange_info/dex_compared_to_cex.dart';
import 'simple/form/exchange_info/exchange_rate.dart';
import 'simple/form/taker/coin_item/coin_group.dart';
import 'simple/form/taker/coin_item/trade_controller.dart';
import 'simple/form/taker/taker_form_content.dart';

class DexNetworkSelector extends StatefulWidget {
  const DexNetworkSelector({
    required this.komodo,
    this.gleec = const GleecMarketView(),
    super.key,
  });
  final Widget komodo;
  final Widget gleec;
  @override
  State<DexNetworkSelector> createState() => _DexNetworkSelectorState();
}

class _DexNetworkSelectorState extends State<DexNetworkSelector> {
  bool gleec = false;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('DEX network'),
          for (final entry in {
            false: 'Komodo 8762',
            true: 'GLEEC 6133',
          }.entries)
            Semantics(
              button: true,
              selected: gleec == entry.key,
              child: DexTextButton(
                text: entry.value,
                isActive: gleec == entry.key,
                onTap: () => setState(() => gleec = entry.key),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Expanded(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: gleec,
              child: ExcludeFocus(
                excluding: gleec,
                child: TickerMode(enabled: !gleec, child: widget.komodo),
              ),
            ),
            if (gleec) widget.gleec,
          ],
        ),
      ),
    ],
  );
}

class GleecMarketView extends StatefulWidget {
  const GleecMarketView({super.key, this.market});
  final GleecMarket? market;
  @override
  State<GleecMarketView> createState() => _GleecMarketViewState();
}

class _GleecMarketViewState extends State<GleecMarketView> {
  String base = 'LCC', rel = 'LTC';
  bool maker = false,
      best = false,
      loading = false,
      failed = false,
      slow = false;
  String? selected;
  bool? pickingSell;
  Orderbook? book;
  int generation = 0;
  final amount = TextEditingController(), makerPrice = TextEditingController();
  Timer? timer;
  late final offers = SharedBestOffersRepository(
    currentGeneration: () => 0,
    request: (query) => (widget.market ?? GleecMarket.instance).best(
      query.coin,
      buy: query.side == BestOfferSide.buy,
      volume: query.volume == null
          ? null
          : formatBestOfferNumber(query.volume!, 18),
    ),
  );

  @override
  void initState() {
    super.initState();
    refreshBook();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!best) refreshBook();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    amount.dispose();
    makerPrice.dispose();
    super.dispose();
  }

  Future<void> refreshBook() async {
    if (loading) return;
    final ticket = generation;
    loading = true;
    slow = false;
    final waiting = Timer(const Duration(seconds: 20), () {
      if (mounted && ticket == generation && loading) {
        setState(() => slow = true);
      }
    });
    try {
      final result = Orderbook.fromSdkResponse(
        await (widget.market ?? GleecMarket.instance).book(base, rel),
      );
      if (mounted && ticket == generation)
        setState(() {
          book = result;
          failed = false;
        });
    } catch (_) {
      if (mounted && ticket == generation)
        setState(() {
          book = null;
          failed = true;
        });
    } finally {
      waiting.cancel();
      if (ticket == generation) loading = false;
    }
  }

  void pair(String sell, String buy) {
    if (sell == base && buy == rel) return;
    setState(() {
      base = sell;
      rel = buy;
      generation++;
      loading = false;
      failed = false;
      book = null;
      selected = null;
      makerPrice.clear();
    });
    refreshBook();
  }

  int selectionRevision = 0;
  Future<void> previewOffer(BestOffersQuery query, BestOffer offer) async {
    final revision = ++selectionRevision;
    final pairGeneration = generation;
    try {
      final snapshot = await offers.fetch(query);
      if (!mounted ||
          !best ||
          maker ||
          revision != selectionRevision ||
          generation != pairGeneration)
        return;
      final fresh = snapshot.offers
          .where((o) => o.coin == offer.coin && o.uuid == offer.uuid)
          .firstOrNull;
      if (fresh == null ||
          query.volume == null ||
          !fresh.fits(query.volume!) ||
          fresh.price != offer.price) {
        throw StateError('Offer changed');
      }
      final selling = query.side == BestOfferSide.sell;
      final sell = selling ? query.coin : fresh.coin;
      final outgoing = fresh.sellVolume(query);
      final scale = context.read<CoinsRepo>().getCoin(sell)?.decimals ?? 8;
      if ((outgoing.numerator * BigInt.from(10).pow(scale)) %
              outgoing.denominator !=
          BigInt.zero) {
        throw StateError('Amount exceeds asset precision');
      }
      pair(sell, selling ? fresh.coin : query.coin);
      setState(() {
        selected = fresh.uuid;
        amount.text = formatBestOfferNumber(outgoing, scale.clamp(0, 18));
        best = false;
      });
      refreshBook();
    } catch (_) {
      if (mounted && revision == selectionRevision)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Offer unavailable. Refresh Best Orders.'),
          ),
        );
    }
  }

  Widget field(bool sell, Coin? coin, String receive) {
    return FrontPlate(
      child: Column(
        children: [
          DexFormGroupHeader(title: sell ? 'Sell' : 'Buy'),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 6, 16, 16),
            child: Row(
              children: [
                CoinGroup(
                  TradeCoinController(
                    coin: coin,
                    isOpened: pickingSell == sell,
                    isEnabled: true,
                    onTap: () => setState(
                      () => pickingSell = pickingSell == sell ? null : sell,
                    ),
                  ),
                ),
                Expanded(
                  child: sell
                      ? TextField(
                          controller: amount,
                          textAlign: TextAlign.end,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            hintText: '0',
                            border: InputBorder.none,
                          ),
                        )
                      : Text(
                          receive,
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.read<CoinsRepo>();
    final policy = context.watch<TradingStatusBloc>().state;
    final coins =
        repo
            .getKnownCoins(excludeExcludedAssets: true)
            .where(
              (c) =>
                  !c.walletOnly &&
                  !c.isTestCoin &&
                  !c.isSuspended &&
                  !policy.isAssetBlocked(c.id),
            )
            .toList()
          ..sort((a, b) => a.abbr.compareTo(b.abbr));
    final sell = repo.getCoin(base), buy = repo.getCoin(rel);
    final bids = [...?book?.bids]..sort((a, b) => b.price.compareTo(a.price));
    final bid = selected == null
        ? bids.firstOrNull
        : bids.where((o) => o.uuid == selected).firstOrNull;
    final rate = maker
        ? parseBestOffersVolume(makerPrice.text, buy?.decimals ?? 8)
        : bid?.price;
    final qty = parseBestOffersVolume(amount.text, sell?.decimals ?? 8);
    final fits =
        maker ||
        (qty != null &&
            bid != null &&
            qty <= bid.maxVolume &&
            qty >= (bid.minVolume ?? Rational.zero));
    final receive = qty == null || rate == null || !fits
        ? '—'
        : displayBestOfferNumber(qty * rate, buy?.decimals.clamp(0, 18) ?? 8);
    final form = SwapFormPlate(
      switcher: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 12,
          children: [
            for (final item in {
              false: 'Taker order',
              true: 'Maker order',
            }.entries)
              DexTextButton(
                text: item.value,
                isActive: maker == item.key,
                onTap: () => setState(() {
                  selectionRevision++;
                  maker = item.key;
                }),
              ),
          ],
        ),
      ),
      fields: Column(
        children: [
          DexFlipButtonOverlapper(
            onTap: () async {
              pair(rel, base);
              return true;
            },
            topWidget: field(true, sell, receive),
            bottomWidget: field(false, buy, receive),
          ),
          if (pickingSell != null)
            CoinsTable(
              onSelect: (coin) {
                final selling = pickingSell!;
                setState(() => pickingSell = null);
                if (!coins.any((c) => c.abbr == coin.abbr)) return;
                if (coin.abbr == (selling ? rel : base)) {
                  pair(rel, base);
                  return;
                }
                pair(selling ? coin.abbr : base, selling ? rel : coin.abbr);
              },
            ),
          if (maker)
            TextField(
              controller: makerPrice,
              onChanged: (_) => setState(() {}),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(labelText: 'Price ($rel per $base)'),
            ),
        ],
      ),
      errors: qty != null && !maker && bid != null && !fits
          ? const Text('Amount outside this offer’s limits.')
          : const SizedBox.shrink(),
      details: DexInfoContainer(
        children: [
          ExchangeRate(base: base, rel: rel, rate: rate),
          const SizedBox(height: 8),
          DexComparedToCex(base: sell, rel: buy, rate: rate),
          const SizedBox(height: 8),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text('Total fees'), Text('—')],
          ),
        ],
      ),
      actions: Row(
        children: [
          UiLightButton(
            width: 100,
            height: 40,
            text: 'Clear',
            onPressed: () => setState(() {
              amount.clear();
              makerPrice.clear();
              selected = null;
            }),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: UiPrimaryButton(
              text: 'Trading unavailable on 6133',
              height: 40,
              onPressed: null,
            ),
          ),
        ],
      ),
    );
    final side = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MarketOrdersTabs(
          bestOrders: best,
          onChanged: (v) {
            setState(() {
              selectionRevision++;
              best = v;
            });
            if (!v) refreshBook();
          },
        ),
        const SizedBox(height: 10),
        if (best)
          BestOrdersPanel(
            repository: offers,
            generation: 0,
            assets: [
              for (final c in coins)
                BestOffersAsset(c.abbr, active: false, decimals: c.decimals),
            ],
            initialCoin: base,
            signedIn: false,
            quoteOnly: true,
            canUseOffer: !maker,
            priceOf: (id) => repo.getCoin(id)?.usdPrice?.price?.toRational(),
            onUse: previewOffer,
          )
        else
          OrderbookCard(
            child: failed
                ? TextButton(
                    onPressed: refreshBook,
                    child: const Text('Order book unavailable · Retry'),
                  )
                : book == null
                ? slow
                      ? const Text(
                          'Market response is taking longer than expected. Still waiting for the current request.',
                        )
                      : const Center(child: UiSpinner())
                : OrderbookTable(
                    book!,
                    selectedOrderUuid: maker ? null : bid?.uuid,
                    onBidClick: (o) => setState(() {
                      if (maker) {
                        makerPrice.text = formatBestOfferNumber(o.price);
                      } else {
                        selected = o.uuid;
                      }
                    }),
                    onAskClick: maker
                        ? (o) => setState(
                            () => makerPrice.text = formatBestOfferNumber(
                              o.price,
                            ),
                          )
                        : null,
                  ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, size) {
        if (size.maxWidth < 700)
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [form, const SizedBox(height: 16), side],
          );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Spacer(),
            Flexible(flex: 6, child: SingleChildScrollView(child: form)),
            Expanded(
              flex: 5,
              child: Padding(
                padding: const EdgeInsets.only(left: 20),
                child: SingleChildScrollView(child: side),
              ),
            ),
          ],
        );
      },
    );
  }
}
