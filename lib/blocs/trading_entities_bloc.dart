import 'package:web_dex/services/dex_network/network_session.dart';
import 'dart:async';

import 'package:collection/collection.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:rational/rational.dart';
import 'package:web_dex/blocs/bloc_base.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/mm2/mm2_api/mm2_api.dart';
import 'package:web_dex/mm2/mm2_api/rpc/cancel_order/cancel_order_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/max_taker_vol/max_taker_vol_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/max_taker_vol/max_taker_vol_response.dart';
import 'package:web_dex/mm2/mm2_api/rpc/my_recent_swaps/my_recent_swaps_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/my_recent_swaps/my_recent_swaps_response.dart';
import 'package:web_dex/mm2/mm2_api/rpc/recover_funds_of_swap/recover_funds_of_swap_request.dart';
import 'package:web_dex/mm2/mm2_api/rpc/recover_funds_of_swap/recover_funds_of_swap_response.dart';
import 'package:web_dex/model/main_menu_value.dart';
import 'package:web_dex/model/my_orders/my_order.dart';
import 'package:web_dex/model/swap.dart';
import 'package:web_dex/model/trading_entity_id.dart';
import 'package:web_dex/router/state/routing_state.dart';
import 'package:web_dex/services/orders_service/my_orders_service.dart';
import 'package:web_dex/shared/utils/kdf_wallet_authority.dart';
import 'package:web_dex/shared/utils/utils.dart';

/// The live wallet stopped being the one a trading mutation was bound to.
final class _TradingWalletChanged implements Exception {
  const _TradingWalletChanged();
}

/// Lifecycle of a single `recover_funds_of_swap` submission.
///
/// [uncertain] is deliberately distinct from failure: the request may have
/// reached KDF and moved funds even though this client never saw the reply.
/// Re-submitting from that state could double-spend the recovery, so the
/// button stays locked until a later swap snapshot resolves it.
enum RecoverySubmissionStatus { idle, submitting, accepted, uncertain }

/// An empty list is authoritative only after a successful read in this session.
enum MarketReadStatus {
  loading, ready, unavailable, stale;

  String countLabel(int count) => switch (this) {
    loading => '…',
    unavailable => '—',
    stale => count == 0 ? '—' : '$count*',
    ready => '$count',
  };
}

class TradingEntitiesBloc implements BlocBase {
  TradingEntitiesBloc(
    KomodoDefiSdk kdfSdk,
    Mm2Api mm2Api,
    MyOrdersService myOrdersService,
  ) : _mm2Api = mm2Api,
      _myOrdersService = myOrdersService,
      _kdfSdk = kdfSdk {
    _authModeListener = _kdfSdk.auth.watchCurrentUser().listen(
      (user) => _onAuthObservation(user?.walletId.compoundId),
      onError: (_) => _onAuthObservation(null, unavailable: true),
      onDone: () => _onAuthObservation(null, unavailable: true),
    );
    DexNetworkSession.instance.addListener(_onMarketChanged);
    unawaited(_initializeWalletScope());
  }

  final KomodoDefiSdk _kdfSdk;
  final MyOrdersService _myOrdersService;
  final Mm2Api _mm2Api;
  StreamSubscription<KdfUser?>? _authModeListener;
  List<MyOrder> _myOrders = [];
  List<Swap> _swaps = [];
  Timer? timer;
  bool _closed = false;
  int _marketGeneration = DexNetworkSession.instance.generation;
  void _onMarketChanged() {
    final session = DexNetworkSession.instance;
    if (!session.parallel ||
        _closed ||
        _marketGeneration == session.generation) {
      return;
    }
    _marketGeneration = session.generation;
    _authObservationEpoch++;
    _synchronizeWallet(_walletId, forceSessionChange: true);
    unawaited(_poll());
  }

  DateTime? _lastFetchAt;
  Object? _activeRead;
  MarketReadStatus _ordersStatus = MarketReadStatus.loading;
  Timer? _orderRetry;
  Object? _manualRead;
  MarketReadStatus get ordersStatus => _ordersStatus;
  MarketReadStatus _historyStatus = MarketReadStatus.loading;
  MarketReadStatus get historyStatus => _historyStatus;

  /// Compound ID of the wallet every cached order, swap and in-flight mutation
  /// below belongs to. `null` means signed out, which disables every guard.
  String? _walletId;

  /// Bumped on every wallet transition, including re-auth into the same
  /// wallet. Async work captures it and refuses to publish or mutate if it has
  /// moved on, so a late response can never land against the wrong session.
  int _walletGeneration = 0;

  /// Bumped on every auth observation so a stale [_initializeWalletScope] or
  /// [fetch] recheck cannot overwrite a newer observation.
  int _authObservationEpoch = 0;

  /// Set when the auth stream errors or closes. Trading is disabled entirely
  /// while true: we cannot prove which wallet, if any, is live.
  bool _authObservationUnavailable = false;
  int _fetchGeneration = 0;

  // Only a confirmed cancellation can hide a UUID. Keep the two markets
  // separate, even across a quick market switch and a late book response.
  final _cancelled = <DexNetwork, Set<String>>{};
  bool wasCancelled(String? uuid) {
    final ids = _cancelled[DexNetworkSession.instance.network];
    return ids != null && ids.contains(normalizeTradingEntityUuid(uuid));
  }

  final Map<String, Future<String?>> _cancelOrderInFlight = {};
  final Map<String, Future<RecoverFundsOfSwapResponse?>> _recoveryInFlight = {};
  final Map<String, Map<String, RecoverySubmissionStatus>>
  _recoveryStatusesByWallet = {};
  final StreamController<Map<String, RecoverySubmissionStatus>>
  _recoveryStatusController =
      StreamController<Map<String, RecoverySubmissionStatus>>.broadcast();

  /// Per-swap recovery lifecycle for the live wallet, keyed by canonical UUID.
  Stream<Map<String, RecoverySubmissionStatus>> get outRecoveryStatuses =>
      _recoveryStatusController.stream;

  RecoverySubmissionStatus recoveryStatusFor(String uuid) {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null) return RecoverySubmissionStatus.idle;
    return _currentRecoveryStatuses[normalizedUuid] ??
        RecoverySubmissionStatus.idle;
  }

  Map<String, RecoverySubmissionStatus> get _currentRecoveryStatuses {
    final walletId = _walletId;
    if (walletId == null) return const {};
    return _recoveryStatusesByWallet.putIfAbsent(walletId, () => {});
  }

  static const Duration _pollingInterval = Duration(seconds: 10);
  static const Duration _backgroundFetchInterval = Duration(seconds: 45);
  static const int _initialSwapsLimit = 1000;
  static const int _refreshSwapsLimit = 250;

  final StreamController<List<MyOrder>> _myOrdersController =
      StreamController<List<MyOrder>>.broadcast();
  Sink<List<MyOrder>> get _inMyOrders => _myOrdersController.sink;
  Stream<List<MyOrder>> get outMyOrders => _myOrdersController.stream;
  List<MyOrder> get myOrders => _myOrders;
  set myOrders(List<MyOrder> orderList) {
    orderList.sort((first, second) => second.createdAt - first.createdAt);
    _myOrders = orderList;
    _inMyOrders.add(_myOrders);
  }

  final StreamController<List<Swap>> _swapsController =
      StreamController<List<Swap>>.broadcast();
  Sink<List<Swap>> get _inSwaps => _swapsController.sink;
  Stream<List<Swap>> get outSwaps => _swapsController.stream;
  List<Swap> get swaps => _swaps;
  set swaps(List<Swap> swapList) {
    swapList.sort(
      (first, second) =>
          (second.myInfo?.startedAt ?? 0) - (first.myInfo?.startedAt ?? 0),
    );
    _swaps = swapList;
    _inSwaps.add(_swaps);
  }

  void _onAuthObservation(String? walletId, {bool unavailable = false}) {
    if (_closed) return;
    _authObservationUnavailable = unavailable;
    _authObservationEpoch++;
    _cancelled.clear();
    _synchronizeWallet(walletId, forceSessionChange: true);
    if (walletId != null && timer != null) unawaited(_poll());
  }

  Future<void> _initializeWalletScope() async {
    final observationEpoch = _authObservationEpoch;
    String? walletId;
    try {
      walletId = (await _kdfSdk.auth.currentUser)?.walletId.compoundId;
    } catch (_) {
      walletId = null;
    }
    if (_closed || observationEpoch != _authObservationEpoch) return;
    _synchronizeWallet(walletId);
    if (walletId != null && timer != null) unawaited(_poll());
  }

  /// Rebinds every piece of wallet-scoped state to [walletId].
  ///
  /// [forceSessionChange] treats a same-ID observation as a new session, which
  /// is what a sign-out/sign-in into the same wallet actually is.
  void _synchronizeWallet(String? walletId, {bool forceSessionChange = false}) {
    if (_authObservationUnavailable) walletId = null;
    if (_closed || (!forceSessionChange && walletId == _walletId)) return;

    // A submission we can no longer observe is not a failure — it may have
    // been applied by KDF. Preserve that ambiguity against the old wallet.
    final previousStatuses = _recoveryStatusesByWallet[_walletId];
    if (previousStatuses != null) {
      for (final entry in previousStatuses.entries.toList()) {
        if (entry.value == RecoverySubmissionStatus.submitting) {
          previousStatuses[entry.key] = RecoverySubmissionStatus.uncertain;
        }
      }
    }

    if (_walletId != walletId) _cancelled.clear();
    _walletId = walletId;
    _walletGeneration++;
    _orderRetry?.cancel();
    _manualRead = null;
    _fetchGeneration++;
    _historyStatus = _ordersStatus = _authObservationUnavailable
        ? MarketReadStatus.unavailable
        : MarketReadStatus.loading;
    _lastFetchAt = null;
    _activeRead = null;
    _cancelOrderInFlight.clear();
    _recoveryInFlight.clear();
    myOrders = [];
    swaps = [];
    _recoveryStatusController.add(Map.unmodifiable(_currentRecoveryStatuses));
  }

  bool _isCurrentWallet(String walletId, int generation) {
    return !_closed && _walletId == walletId && _walletGeneration == generation;
  }

  /// Asserts that [walletId]/[generation] is still KDF's live wallet, reading
  /// past the SDK's auth cache. Throws [_TradingWalletChanged] otherwise.
  Future<void> _requireFreshWallet(String walletId, int generation) async {
    if (_authObservationUnavailable ||
        !_isCurrentWallet(walletId, generation)) {
      throw const _TradingWalletChanged();
    }
    String? freshWalletId;
    try {
      freshWalletId = await freshKdfCurrentWalletId(_kdfSdk);
    } on Object {
      _onAuthObservation(null, unavailable: true);
      throw const _TradingWalletChanged();
    }
    if (freshWalletId != walletId || !_isCurrentWallet(walletId, generation)) {
      _synchronizeWallet(freshWalletId, forceSessionChange: true);
      throw const _TradingWalletChanged();
    }
  }

  Future<void> fetch() async {
    if (_closed || _authObservationUnavailable) return;
    // Explicit post-trade refreshes may supersede a poll. A tab change must
    // never supersede either of them or invalidate their pending results.
    final read = _activeRead = Object();
    try {
      await _fetchSnapshot();
    } finally {
      if (identical(_activeRead, read)) _activeRead = null;
    }
  }

  Future<void> _fetchSnapshot() async {
    final observationEpoch = _authObservationEpoch;
    KdfUser? user;
    try {
      user = await freshKdfCurrentUser(_kdfSdk);
    } catch (_) {
      if (!_closed && observationEpoch == _authObservationEpoch) {
        // The daemon may still be coming online at login. Fail closed, but
        // allow a later poll to reverify the session if the auth stream is healthy.
        _synchronizeWallet(null, forceSessionChange: true);
        _historyStatus = _ordersStatus = MarketReadStatus.unavailable;
      }
      return;
    }
    if (_closed || observationEpoch != _authObservationEpoch) return;
    final currentWalletId = user?.walletId.compoundId;
    _synchronizeWallet(currentWalletId);
    if (currentWalletId == null) return;

    final walletGeneration = _walletGeneration;
    final fetchGeneration = ++_fetchGeneration;
    bool current() => _isCurrentWallet(currentWalletId, walletGeneration) &&
        fetchGeneration == _fetchGeneration;

    // Neither request depends on the other. Publish each result as it arrives,
    // but never after a wallet change, network switch or a newer refresh.
    Future<void> readSwaps() async {
      final initial = _historyStatus == MarketReadStatus.loading ||
          _historyStatus == MarketReadStatus.unavailable;
      final request = MyRecentSwapsRequest(
        limit: initial ? _initialSwapsLimit : _refreshSwapsLimit,
      );
      final result = await _readMarket(() => getRecentSwaps(request));
      if (!current()) return;
      if (result == null) {
        _historyStatus = _swaps.isEmpty
            ? MarketReadStatus.unavailable
            : MarketReadStatus.stale;
        _inSwaps.add(_swaps);
        return;
      }
      _historyStatus = MarketReadStatus.ready;
      swaps = _mergeSwaps(_swaps, result).toList();
      _reconcileRecoveryStatuses(_swaps);
    }

    _orderRetry?.cancel();
    _manualRead = null;
    await Future.wait([_readOrders(current, retry: true), readSwaps()]);
    if (!current()) return;
    _lastFetchAt = _historyStatus == MarketReadStatus.ready &&
            _ordersStatus == MarketReadStatus.ready
        ? DateTime.now()
        : null;
  }

  Future<void> _readOrders(bool Function() current, {required bool retry}) async {
    // freshKdfCurrentUser has just checked the SDK and the daemon. Repeating
    // isSignedIn here queues another exclusive identity read behind every
    // activation at login, using up the timeout before my_orders is even sent.
    final result = await _readMarket(_myOrdersService.getOrdersForVerifiedWallet);
    if (!current()) return;
    if (result == null) {
      _ordersStatus = _myOrders.isEmpty
          ? MarketReadStatus.unavailable
          : MarketReadStatus.stale;
      _inMyOrders.add(_myOrders);
      if (retry && timer != null) {
        _orderRetry = Timer(const Duration(seconds: 2), () {
          if (current()) unawaited(retryOrders());
        });
      }
      return;
    }
    _ordersStatus = MarketReadStatus.ready;
    myOrders = result.where((o) => !wasCancelled(o.uuid)).toList();
  }

  /// Retry the read alone, even while the history response is pending.
  Future<void> retryOrders() async {
    final wallet = _walletId;
    if (_closed || _authObservationUnavailable || wallet == null ||
        _manualRead != null ||
        (_ordersStatus != MarketReadStatus.unavailable &&
         _ordersStatus != MarketReadStatus.stale)) {
      return;
    }
    _orderRetry?.cancel();
    final claim = _manualRead = Object();
    final generation = _walletGeneration;
    final fetch = _fetchGeneration;
    bool current() => identical(_manualRead, claim) &&
        _isCurrentWallet(wallet, generation) && fetch == _fetchGeneration &&
        !_authObservationUnavailable;
    if (_myOrders.isEmpty) {
      _ordersStatus = MarketReadStatus.loading;
      _inMyOrders.add(_myOrders);
    }
    try {
      final user = await freshKdfCurrentUser(_kdfSdk);
      if (!current()) return;
      if (user?.walletId.compoundId != wallet) {
        _synchronizeWallet(user?.walletId.compoundId, forceSessionChange: true);
        return;
      }
      await _readOrders(current, retry: false);
    } on KdfWalletAuthorityUnavailable {
      if (current()) _synchronizeWallet(null, forceSessionChange: true);
    } finally {
      if (identical(_manualRead, claim)) _manualRead = null;
    }
  }

  Future<T?> _readMarket<T>(Future<T?> Function() read) async {
    try {
      return await read().timeout(const Duration(seconds: 20));
    } on Exception {
      return null;
    } on TypeError {
      // A malformed order row must not stop the independent history read.
      return null;
    }
  }

  @override
  void dispose() {
    DexNetworkSession.instance.removeListener(_onMarketChanged);
    _closed = true;
    _authObservationUnavailable = true;
    _authModeListener?.cancel();
    _orderRetry?.cancel();
    timer?.cancel();
    _myOrdersController.close();
    _swapsController.close();
    _recoveryStatusController.close();
  }

  int? _pollGeneration;
  bool get _readBusy =>
      _activeRead != null || _pollGeneration == _walletGeneration;

  /// On entry, keep the current rows on screen and recheck an older snapshot
  /// without waiting for the background timer. Reuse very recent successes.
  void refreshOnView() {
    if (_closed || _walletId == null || _authObservationUnavailable || _readBusy) {
      return;
    }
    final last = _lastFetchAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 2)) {
      return;
    }
    // A previous zero is not a fresh result. Keep any non-empty list visible
    // while the other tab can show its own independent loading indicator.
    if (_myOrders.isEmpty && _ordersStatus != MarketReadStatus.loading) {
      _ordersStatus = MarketReadStatus.loading;
      _inMyOrders.add(_myOrders);
    }
    if (_swaps.isEmpty && _historyStatus != MarketReadStatus.loading) {
      _historyStatus = MarketReadStatus.loading;
      _inSwaps.add(_swaps);
    }
    unawaited(_poll());
  }

  void runUpdate() {
    if (_closed || timer != null) return;
    timer = Timer.periodic(_pollingInterval, (_) {
      if (!_closed && _shouldRunBackgroundFetch()) unawaited(_poll());
    });
    if (_walletId != null) unawaited(_poll());
  }

  Future<void> _poll() async {
    final generation = _walletGeneration;
    if (_closed || _readBusy) return;
    _pollGeneration = generation;
    try {
      await fetch();
    } catch (e) {
      if (e is StateError && e.message.contains('disposed')) {
        _closed = true;
      } else {
        await log('Market refresh failed', path: 'TradingEntitiesBloc.fetch');
      }
    } finally {
      if (_pollGeneration == generation) _pollGeneration = null;
    }
  }

  bool _shouldRunBackgroundFetch() {
    if (_isTradingMenuActive) return true;
    if (_lastFetchAt == null) return true;
    return DateTime.now().difference(_lastFetchAt!) >= _backgroundFetchInterval;
  }

  bool get _isTradingMenuActive {
    return routingState.selectedMenu == MainMenuValue.dex;
  }

  List<Swap> _mergeSwaps(List<Swap> existing, List<Swap> incoming) {
    if (existing.isEmpty) return incoming;
    if (incoming.isEmpty) return existing;

    final merged = <String, Swap>{for (final swap in existing) swap.uuid: swap};
    for (final swap in incoming) {
      merged[swap.uuid] = swap;
    }
    return merged.values.toList();
  }

  /// Cancels [uuid] at most once.
  ///
  /// Concurrent callers share the single in-flight request, and the wallet is
  /// re-verified immediately before the RPC leaves the client.
  Future<String?> cancelOrder(String uuid) async {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null || !canCancelOrder(normalizedUuid)) {
      return LocaleKeys.somethingWrong.tr();
    }
    final existing = _cancelOrderInFlight[normalizedUuid];
    if (existing != null) return existing;

    final operation = _cancelOrderForCurrentWallet(normalizedUuid);
    _cancelOrderInFlight[normalizedUuid] = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_cancelOrderInFlight[normalizedUuid], operation)) {
          _cancelOrderInFlight.remove(normalizedUuid);
        }
      }),
    );
    return operation;
  }

  Future<String?> _cancelOrderForCurrentWallet(String uuid) async {
    final market = DexNetworkSession.instance;
    final review = market.generation;
    final walletId = _walletId;
    final generation = _walletGeneration;
    if (walletId == null) return LocaleKeys.somethingWrong.tr();
    try {
      await _requireFreshWallet(walletId, generation);
      if (!canCancelOrder(uuid)) return LocaleKeys.somethingWrong.tr();
      final Map<String, dynamic> response = await market.submitReviewed(
        review,
        () => _mm2Api.cancelOrder(
          CancelOrderRequest(uuid: uuid),
          beforeMutation: () async {
            await _requireFreshWallet(walletId, generation);
            if (!canCancelOrder(uuid)) throw const _TradingWalletChanged();
          },
        ),
        method: 'cancel_order',
      );
      // Both legacy KDF cancel_order handlers return {"result":"success"}.
      // Do not hide pending, rejected or ambiguous orders.
      if (response['error'] != null ||
          response['error_type'] != null ||
          response['result'] != 'success' ||
          !_isCurrentWallet(walletId, generation) ||
          !market.canSubmit(review)) {
        return LocaleKeys.somethingWrong.tr();
      }
      (_cancelled[market.network] ??= <String>{}).add(uuid);
      myOrders = _myOrders
          .where((order) => normalizeTradingEntityUuid(order.uuid) != uuid)
          .toList();
      return null;
    } catch (_) {
      return LocaleKeys.somethingWrong.tr();
    }
  }

  bool isCoinBusy(String coin) {
    return (_swaps
                .where((swap) => !swap.isCompleted)
                .where((swap) => swap.sellCoin == coin || swap.buyCoin == coin)
                .toList()
                .length +
            _myOrders
                .where((order) => order.base == coin || order.rel == coin)
                .toList()
                .length) >
        0;
  }

  bool hasActiveSwap(String coin) {
    return _swaps
        .where((swap) => !swap.isCompleted)
        .any((swap) => swap.sellCoin == coin || swap.buyCoin == coin);
  }

  bool hasOpenOrders(String coin) {
    return _myOrders.any((order) => order.base == coin || order.rel == coin);
  }

  int openOrdersCount(String coin) {
    return _myOrders
        .where((order) => order.base == coin || order.rel == coin)
        .length;
  }

  Future<void> cancelOrdersForCoin(String coin) async {
    final futures = _myOrders
        .where((o) => o.base == coin || o.rel == coin)
        .map((o) => cancelOrder(o.uuid));
    await Future.wait(futures);
  }

  double getPriceFromAmount(Rational sellAmount, Rational buyAmount) {
    final sellDoubleAmount = sellAmount.toDouble();
    final buyDoubleAmount = buyAmount.toDouble();

    if (sellDoubleAmount == 0 || buyDoubleAmount == 0) return 0;
    return buyDoubleAmount / sellDoubleAmount;
  }

  String getTypeString(bool isTaker) =>
      isTaker ? LocaleKeys.takerOrder.tr() : LocaleKeys.makerOrder.tr();

  /// Whether [uuid] names an order the live wallet may still cancel.
  ///
  /// This is the single source of truth for both the button's enabled state
  /// and the bloc's own pre-RPC check, so the UI can never offer an action the
  /// bloc would refuse.
  bool canCancelOrder(String uuid) {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null || _walletId == null) return false;
    return _myOrders.any(
      (order) =>
          order.cancelable &&
          normalizeTradingEntityUuid(order.uuid) == normalizedUuid,
    );
  }

  List<String> get cancellableOrderIds => List<String>.unmodifiable(
    _myOrders
        .where((order) => order.cancelable)
        .map((order) => normalizeTradingEntityUuid(order.uuid))
        .whereType<String>(),
  );

  /// Whether [uuid] names a swap of the live wallet that KDF still reports as
  /// recoverable. Once KDF stops reporting it, recovery has been applied.
  bool canRecoverSwap(String uuid) {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null || _walletId == null) return false;
    return _swaps.any(
      (swap) =>
          normalizeTradingEntityUuid(swap.uuid) == normalizedUuid &&
          swap.recoverable,
    );
  }

  Swap? getSwap(String uuid) {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null) return null;
    return swaps.firstWhereOrNull(
      (swap) => normalizeTradingEntityUuid(swap.uuid) == normalizedUuid,
    );
  }

  double getProgressFillSwap(MyOrder order) {
    final List<Swap> swaps = (order.startedSwaps ?? [])
        .map((id) => getSwap(id))
        .whereType<Swap>()
        .toList();
    final double swapFill = swaps.fold(
      0,
      (previousValue, swap) => previousValue + (swap.myInfo?.myAmount ?? 0),
    );
    return swapFill / order.baseAmount.toDouble();
  }

  Future<void> cancelAllOrders() async {
    await Future.wait(cancellableOrderIds.map(cancelOrder));
  }

  Future<List<Swap>?> getRecentSwaps(MyRecentSwapsRequest request) async {
    final MyRecentSwapsResponse? response = await _mm2Api.getMyRecentSwaps(
      request,
    );
    if (response == null) {
      return null;
    }

    return response.result.swaps;
  }

  /// Submits `recover_funds_of_swap` for [uuid] at most once.
  ///
  /// Returns `null` without contacting KDF when the swap is not recoverable by
  /// the live wallet, or when a previous submission has not resolved to
  /// [RecoverySubmissionStatus.idle].
  Future<RecoverFundsOfSwapResponse?> recoverFundsOfSwap(String uuid) async {
    final normalizedUuid = normalizeTradingEntityUuid(uuid);
    if (normalizedUuid == null || !canRecoverSwap(normalizedUuid)) return null;
    if (recoveryStatusFor(normalizedUuid) != RecoverySubmissionStatus.idle) {
      return null;
    }
    final existing = _recoveryInFlight[normalizedUuid];
    if (existing != null) return existing;

    final operation = _recoverFundsForCurrentWallet(normalizedUuid);
    _recoveryInFlight[normalizedUuid] = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_recoveryInFlight[normalizedUuid], operation)) {
          _recoveryInFlight.remove(normalizedUuid);
        }
      }),
    );
    return operation;
  }

  Future<RecoverFundsOfSwapResponse?> _recoverFundsForCurrentWallet(
    String uuid,
  ) async {
    final walletId = _walletId;
    final generation = _walletGeneration;
    if (walletId == null) return null;
    _setRecoveryStatus(uuid, RecoverySubmissionStatus.submitting);
    try {
      await _requireFreshWallet(walletId, generation);
      if (!canRecoverSwap(uuid)) {
        _resolveRecoveryPreflightAbort(uuid);
        return null;
      }
      final response = await _mm2Api.recoverFundsOfSwap(
        RecoverFundsOfSwapRequest(uuid: uuid),
        beforeMutation: () async {
          await _requireFreshWallet(walletId, generation);
          if (!canRecoverSwap(uuid)) throw const _TradingWalletChanged();
        },
      );
      if (response == null) {
        // The request may still have been applied by KDF; only a later swap
        // snapshot can tell us. Never re-open the button on this path.
        _setRecoveryStatus(uuid, RecoverySubmissionStatus.uncertain);
        return null;
      }
      _setRecoveryStatus(uuid, RecoverySubmissionStatus.accepted);
      return response;
    } catch (_) {
      if (_isCurrentWallet(walletId, generation)) {
        _setRecoveryStatus(uuid, RecoverySubmissionStatus.uncertain);
      }
      return null;
    }
  }

  void _setRecoveryStatus(String uuid, RecoverySubmissionStatus status) {
    if (_closed || _walletId == null) return;
    _currentRecoveryStatuses[uuid] = status;
    _recoveryStatusController.add(Map.unmodifiable(_currentRecoveryStatuses));
  }

  /// Resolves a submission aborted between `submitting` and the RPC.
  ///
  /// If the authoritative snapshot already says the swap is no longer
  /// recoverable, an earlier recovery succeeded; otherwise we cannot tell
  /// whether this attempt reached KDF.
  void _resolveRecoveryPreflightAbort(String uuid) {
    final authoritativeSwap = _swaps.firstWhereOrNull(
      (swap) => normalizeTradingEntityUuid(swap.uuid) == uuid,
    );
    _setRecoveryStatus(
      uuid,
      authoritativeSwap != null && !authoritativeSwap.recoverable
          ? RecoverySubmissionStatus.accepted
          : RecoverySubmissionStatus.uncertain,
    );
  }

  /// Promotes `uncertain` submissions to `accepted` once KDF stops reporting
  /// the swap as recoverable — the only evidence that the recovery landed.
  void _reconcileRecoveryStatuses(List<Swap> authoritativeSwaps) {
    final recoveryStatuses = _currentRecoveryStatuses;
    if (recoveryStatuses.isEmpty) return;
    var changed = false;
    for (final entry in recoveryStatuses.entries.toList()) {
      if (entry.value != RecoverySubmissionStatus.uncertain) continue;
      final swap = authoritativeSwaps.firstWhereOrNull(
        (candidate) => normalizeTradingEntityUuid(candidate.uuid) == entry.key,
      );
      if (swap != null && !swap.recoverable) {
        recoveryStatuses[entry.key] = RecoverySubmissionStatus.accepted;
        changed = true;
      }
    }
    if (changed && !_closed) {
      _recoveryStatusController.add(Map.unmodifiable(recoveryStatuses));
    }
  }

  Future<Rational?> getMaxTakerVolume(String coinAbbr) async {
    final MaxTakerVolResponse? response = await _mm2Api.getMaxTakerVolume(
      MaxTakerVolRequest(coin: coinAbbr),
    );
    if (response == null) {
      return null;
    }

    return fract2rat(response.result.toJson());
  }
}
