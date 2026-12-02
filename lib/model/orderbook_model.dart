import 'dart:async';

import 'package:web_dex/blocs/orderbook_bloc.dart';
import 'package:web_dex/model/coin.dart';

class OrderbookModel {
  OrderbookModel({
    required Coin? base,
    required Coin? rel,
    required this.orderBookRepository,
  }) {
    _base = base;
    _rel = rel;
    _updateListener();
  }

  final OrderbookBloc orderBookRepository;

  Coin? _base;
  Coin? get base => _base;
  Coin? _rel;
  Coin? get rel => _rel;

  void setPair(Coin? base, Coin? rel) {
    final changed = _base?.abbr != base?.abbr || _rel?.abbr != rel?.abbr;
    _base = base;
    _rel = rel;
    if (changed) _updateListener();
  }

  StreamSubscription? _orderbookListener;

  OrderbookResult? _response;
  final _responseCtrl = StreamController<OrderbookResult?>.broadcast();
  Sink<OrderbookResult?> get _inResponse => _responseCtrl.sink;
  Stream<OrderbookResult?> get outResponse => _responseCtrl.stream;
  OrderbookResult? get response => _response;
  set response(OrderbookResult? value) {
    _response = value;
    _inResponse.add(_response);
  }

  bool get isComplete => base?.abbr != null && rel?.abbr != null;

  void dispose() {
    _orderbookListener?.cancel();
    _responseCtrl.close();
  }

  void reload() {
    if (isComplete) orderBookRepository.refresh(base!.abbr, rel!.abbr);
  }

  void _updateListener() {
    _orderbookListener?.cancel();
    if (!isComplete) {
      response = null;
      return;
    }
    response = orderBookRepository.getInitialData(base!.abbr, rel!.abbr);

    final stream = orderBookRepository.getOrderbookStream(
      base!.abbr,
      rel!.abbr,
    );
    _orderbookListener = stream.listen((resp) => response = resp);
  }

  @override
  String toString() {
    return 'OrderbookModel(base:${base?.abbr}, rel:${rel?.abbr} isComplete:$isComplete);';
  }
}
