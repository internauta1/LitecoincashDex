import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'dart:async';
import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart' as rpc;
import 'package:komodo_defi_types/komodo_defi_types.dart'
    show KomodoDefiRpcMethodsExtension;
import 'best_offers.dart';

class SharedBestOffersRepository implements BestOffersRepository {
  SharedBestOffersRepository({
    required this.request,
    required this.currentGeneration,
    this.timeout = const Duration(seconds: 12),
  });
  final Future<rpc.BestOrdersResponse> Function(BestOffersQuery) request;
  final int Function() currentGeneration;
  final Duration timeout;
  final _inFlight = <(int, String), Future<BestOffersSnapshot>>{};
  @override
  Future<BestOffersSnapshot> fetch(BestOffersQuery query) {
    if (currentGeneration() != query.generation) {
      throw StateError('Session changed');
    }
    final market = DexNetworkSession.instance.generation;
    final key = (market, query.key);
    var task = _inFlight[key];
    if (task == null) {
      task = _load(query, market);
      _inFlight[key] = task;
      void release() {
        if (identical(_inFlight[key], task)) _inFlight.remove(key);
      }

      unawaited(
        task.then<void>(
          (_) => release(),
          onError: (Object _, StackTrace __) => release(),
        ),
      );
    }
    // A UI timeout must not remove an underlying request that is still running.
    return task.timeout(timeout);
  }

  Future<BestOffersSnapshot> _load(BestOffersQuery query, int market) async {
    final result = await request(query);
    if (market != DexNetworkSession.instance.generation ||
        currentGeneration() != query.generation) {
      throw StateError('Session changed');
    }
    return BestOffersSnapshot.fromRpc(query, result);
  }
}

class SdkBestOffersRepository extends SharedBestOffersRepository {
  SdkBestOffersRepository(KomodoDefiSdk sdk)
    : super(
        currentGeneration: () => sdk.auth.authGeneration,
        request: (query) => sdk.client.rpc.orderbook.bestOrders(
          coin: query.coin,
          action: query.side == BestOfferSide.buy
              ? rpc.OrderType.buy
              : rpc.OrderType.sell,
          requestBy: query.volume == null
              ? rpc.RequestBy.number(query.count)
              : rpc.RequestBy.volume(formatBestOfferNumber(query.volume!, 18)),
          excludeMine: true,
        ),
      );
}
