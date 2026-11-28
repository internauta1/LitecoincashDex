import 'package:komodo_defi_rpc_methods/komodo_defi_rpc_methods.dart' as rpc;

/// The direct KDF market is currently available only in the Windows build.
class GleecMarket {
  static final instance = GleecMarket();
  Future<void> stop() async {}
  Future<rpc.OrderbookResponse> book(String base, String rel) =>
      Future.error(UnsupportedError('Windows required'));
  Future<rpc.BestOrdersResponse> best(
    String coin, {
    required bool buy,
    String? volume,
  }) => Future.error(UnsupportedError('Windows required'));
}
