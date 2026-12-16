import 'package:web_dex/services/dex_network/market_quotes.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'dart:async';

import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart'
    show NumericValue, OrderInfo, OrderbookResponse;
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart'
    show KomodoDefiSdk, OrderbookEvent;
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/blocs/bloc_base.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/model/my_orders/my_order.dart';
import 'package:web_dex/shared/utils/utils.dart';

class OrderbookBloc implements BlocBase {
  OrderbookBloc({required KomodoDefiSdk sdk, TradingEntitiesBloc? trading})
      : _sdk = sdk, _trading = trading {
    _orderChanges = trading?.outMyOrders.listen((_) => _pruneCancelled());
    _timer = Timer.periodic(
      _fallbackPollingInterval,
      (_) => _track(_updateOrderbooks()),
    );
  }

  static const Duration _fallbackPollingInterval = Duration(seconds: 15);
  static const Duration _streamStaleTimeout = Duration(seconds: 20);

  final KomodoDefiSdk _sdk;
  final TradingEntitiesBloc? _trading;
  StreamSubscription<List<MyOrder>>? _orderChanges;

  OrderbookResponse _visible(OrderbookResponse book) {
    final trading = _trading;
    if (trading == null) return book;
    bool cancelled(OrderInfo entry) => trading.wasCancelled(entry.uuid);
    if (!book.asks.any(cancelled) && !book.bids.any(cancelled)) return book;
    final asks = book.asks.where((entry) => !cancelled(entry)).toList();
    final bids = book.bids.where((entry) => !cancelled(entry)).toList();
    return OrderbookResponse(
      mmrpc: book.mmrpc,
      base: book.base,
      rel: book.rel,
      bids: bids,
      asks: asks,
      numBids: book.numBids - (book.bids.length - bids.length),
      numAsks: book.numAsks - (book.asks.length - asks.length),
      timestamp: book.timestamp,
    );
  }

  void _pruneCancelled() {
    if (_disposed) return;
    for (final subscription in _subscriptions.values) {
      final current = subscription.initialData?.response;
      if (current == null) continue;
      final visible = _visible(current);
      if (identical(current, visible)) continue;
      final next = OrderbookResult(response: visible);
      subscription.initialData = next;
      subscription.sink.add(next);
    }
  }

  Timer? _timer;
  bool _disposed = false;
  Future<void>? _disposal;
  final _pending = <Future<void>>{};

  void _track(Future<void> task) {
    _pending.add(task);
    unawaited(
      task.whenComplete(() => _pending.remove(task)).catchError((Object _) {}),
    );
  }

  // keys are 'base/rel' Strings
  final Map<String, OrderbookSubscription> _subscriptions = {};

  @override
  Future<void> dispose() => _disposal ??= _disposeInOrder();

  Future<void> _disposeInOrder() async {
    _disposed = true;
    _timer?.cancel();
    await _orderChanges?.cancel();
    while (_pending.isNotEmpty) {
      await Future.wait(_pending.toList());
    }
    final pairs = _subscriptions.keys.toList();
    for (final pair in pairs) {
      await _removeSubscription(pair);
    }
  }

  Future<void> resetNetwork() async {
    final previous = _subscriptions.values.toList();
    _subscriptions.clear();
    for (final subscription in previous) {
      await subscription.streamSubscription?.cancel();
      await subscription.controller.close();
    }
  }

  OrderbookResult? getInitialData(String base, String rel) {
    final String pair = '$base/$rel';
    final OrderbookSubscription? subscription = _subscriptions[pair];

    final updated = subscription?.lastUpdateAt;
    if (updated == null ||
        DateTime.now().difference(updated) >= _streamStaleTimeout) {
      return null;
    }
    return subscription?.initialData;
  }

  Stream<OrderbookResult?> getOrderbookStream(String base, String rel) {
    if (_disposed) return const Stream.empty();
    final String pair = '$base/$rel';
    final OrderbookSubscription? subscription = _subscriptions[pair];

    if (subscription != null) {
      if (getInitialData(base, rel)?.response == null) {
        _track(_fetchOrderbook(pair));
      }
      return subscription.stream;
    } else {
      final controller = StreamController<OrderbookResult?>.broadcast();
      final sink = controller.sink;
      final stream = controller.stream;

      _subscriptions[pair] = OrderbookSubscription(
        initialData: null,
        controller: controller,
        sink: sink,
        stream: stream,
      );

      _ensureStreamSubscription(pair);
      _track(_fetchOrderbook(pair));
      return _subscriptions[pair]!.stream;
    }
  }

  Future<void> _updateOrderbooks() async {
    if (_disposed) return;
    final List<String> pairs = List.of(_subscriptions.keys);
    final List<String> pairsWithoutListeners = [];

    for (String pair in pairs) {
      if (_disposed) return;
      final OrderbookSubscription? subscription = _subscriptions[pair];
      if (subscription == null) {
        continue;
      }
      if (!subscription.controller.hasListener) {
        pairsWithoutListeners.add(pair);
        continue;
      }

      final lastUpdateAt = subscription.lastUpdateAt;
      final hasFreshStreamUpdate =
          lastUpdateAt != null &&
          DateTime.now().difference(lastUpdateAt) < _streamStaleTimeout;
      if (hasFreshStreamUpdate) {
        continue;
      }

      await _fetchOrderbook(pair);
    }

    for (final pair in pairsWithoutListeners) {
      if (_subscriptions[pair]?.controller.hasListener == false) {
        await _removeSubscription(pair);
      }
    }
  }

  void refresh(String base, String rel) =>
      _track(_fetchOrderbook('$base/$rel'));

  Future<void> _removeSubscription(String pair) async {
    final subscription = _subscriptions.remove(pair);
    if (subscription == null) return;

    await subscription.streamSubscription?.cancel();
    await subscription.controller.close();
  }

  void _ensureStreamSubscription(String pair) {
    final session = DexNetworkSession.instance;
    if (session.parallel && session.network == DexNetwork.gleec) return;
    if (_disposed) return;
    final subscription = _subscriptions[pair];
    if (subscription == null) return;
    if (subscription.streamSubscription != null ||
        subscription.streamInitializing) {
      return;
    }

    final coins = pair.split('/');
    subscription.streamInitializing = true;

    final initializing = () async {
      try {
        final streamSubscription = await _sdk.subscribeToOrderbook(
          base: coins[0],
          rel: coins[1],
        );

        streamSubscription
          ..onData((event) {
            if (identical(_subscriptions[pair], subscription))
              _onOrderbookEvent(pair, event);
          })
          ..onError((Object error, StackTrace trace) {
            log(
              'Orderbook stream error for pair $pair',
              path: 'OrderbookBloc._ensureStreamSubscription',
              trace: trace,
              isError: true,
            ).ignore();
          });

        final activeSubscription = _subscriptions[pair];
        if (_disposed || !identical(activeSubscription, subscription)) {
          await streamSubscription.cancel();
          return;
        }
        subscription.streamSubscription = streamSubscription;
      } catch (e, s) {
        log(
          'Failed to subscribe orderbook stream for pair $pair',
          path: 'OrderbookBloc._ensureStreamSubscription',
          trace: s,
          isError: true,
        ).ignore();
      } finally {
        final activeSubscription = _subscriptions[pair];
        if (identical(activeSubscription, subscription)) {
          activeSubscription!.streamInitializing = false;
        }
      }
    }();
    _track(initializing);
  }

  void _onOrderbookEvent(String pair, OrderbookEvent event) {
    if (_disposed) return;
    final subscription = _subscriptions[pair];
    if (subscription == null) return;

    try {
      final response = _mapStreamEventToResponse(event);
      final result = OrderbookResult(response: _visible(response));
      subscription.initialData = result;
      subscription.lastUpdateAt = DateTime.now();
      subscription.sink.add(result);
    } catch (e, s) {
      log(
        'Failed to map orderbook stream event for pair $pair',
        path: 'OrderbookBloc._onOrderbookEvent',
        trace: s,
        isError: true,
      ).ignore();
      _track(_fetchOrderbook(pair));
    }
  }

  Future<void> _fetchOrderbook(String pair) async {
    if (_disposed) return;
    final OrderbookSubscription? subscription = _subscriptions[pair];
    if (subscription == null || subscription.fetching) return;
    subscription.fetching = true;

    final previous = subscription.initialData;
    final List<String> coins = pair.split('/');

    try {
      final OrderbookResponse response = await _sdk.client.rpc.orderbook
          .orderbook(base: coins[0], rel: coins[1]);
      if (_disposed || !identical(_subscriptions[pair], subscription)) return;

      if (!identical(previous, subscription.initialData)) return;
      final result = OrderbookResult(response: _visible(response));
      subscription.initialData = result;
      subscription.lastUpdateAt = DateTime.now();
      subscription.sink.add(result);
    } catch (e, s) {
      if (_disposed ||
          !identical(_subscriptions[pair], subscription) ||
          !identical(previous, subscription.initialData))
        return;
      if (e is MarketPeersUnavailable) {
        final result = OrderbookResult(
          error: e.toString(),
          waitingForPeers: true,
        );
        subscription.initialData = result;
        subscription.sink.add(result);
        return;
      }
      log(
        // Exception message can contain RPC pass, so avoid displaying it and logging it
        'Unexpected orderbook error for pair $pair',
        path: 'OrderbookBloc._fetchOrderbook',
        trace: s,
        isError: true,
      ).ignore();
      final result = OrderbookResult(error: 'Unexpected error for pair $pair');
      subscription.initialData = result;
      subscription.sink.add(result);
    } finally {
      subscription.fetching = false;
    }
  }

  OrderbookResponse _mapStreamEventToResponse(OrderbookEvent event) {
    final asks = event.asks.map(_mapOrderInfo).toList();
    final bids = event.bids.map(_mapOrderInfo).toList();

    return OrderbookResponse(
      mmrpc: '2.0',
      base: event.base,
      rel: event.rel,
      bids: bids,
      asks: asks,
      numBids: bids.length,
      numAsks: asks.length,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }

  OrderInfo _mapOrderInfo(Map<String, dynamic> orderData) {
    final price = orderData['price']?.toString();
    final maxVolume = orderData['max_volume']?.toString();

    if (price == null || maxVolume == null) {
      throw ArgumentError('Orderbook stream entry is missing price/max_volume');
    }

    final minVolume = orderData['min_volume']?.toString();
    final priceValue = NumericValue(decimal: price);
    final maxVolumeValue = NumericValue(decimal: maxVolume);

    return OrderInfo(
      uuid: orderData['uuid']?.toString(),
      pubkey: orderData['pubkey']?.toString(),
      isMine: orderData['is_mine'] is bool
          ? orderData['is_mine'] as bool
          : null,
      price: priceValue,
      baseMaxVolume: maxVolumeValue,
      baseMaxVolumeAggregated: maxVolumeValue,
      baseMinVolume: minVolume == null
          ? null
          : NumericValue(decimal: minVolume),
    );
  }
}

class OrderbookSubscription {
  OrderbookSubscription({
    required this.initialData,
    required this.controller,
    required this.sink,
    required this.stream,
  });

  OrderbookResult? initialData;
  final StreamController<OrderbookResult?> controller;
  final Sink<OrderbookResult?> sink;
  final Stream<OrderbookResult?> stream;
  StreamSubscription<OrderbookEvent>? streamSubscription;
  DateTime? lastUpdateAt;
  bool streamInitializing = false;
  bool fetching = false;
}

class OrderbookResult {
  const OrderbookResult({
    this.response,
    this.error,
    this.waitingForPeers = false,
  });

  final bool waitingForPeers;

  final OrderbookResponse? response;
  final String? error;

  bool get hasError => error != null;
}
