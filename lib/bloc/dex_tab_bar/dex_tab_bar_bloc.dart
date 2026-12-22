import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/market_maker_bot_order_list_repository.dart';
import 'package:web_dex/bloc/market_maker_bot/market_maker_order_list/trade_pair.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/model/dex_list_type.dart';
import 'package:web_dex/model/my_orders/my_order.dart';
import 'package:web_dex/model/swap.dart';
import 'package:web_dex/model/trading_entities_filter.dart';
import 'package:web_dex/views/market_maker_bot/tab_type_enum.dart';

part 'dex_tab_bar_event.dart';
part 'dex_tab_bar_state.dart';

class DexTabBarBloc extends Bloc<DexTabBarEvent, DexTabBarState> {
  DexTabBarBloc(
    this._kdfSdk,
    this._tradingEntitiesBloc,
    this._tradingBotRepository,
  ) : super(const DexTabBarState.initial()) {
    on<TabChanged>(_onTabChanged);
    on<FilterChanged>(_onFilterChanged);
    on<ListenToOrdersRequested>(_onStartListening);
    on<StopListeningToOrdersRequested>(_onStopListening);
    on<MyOrdersUpdated>(_onMyOrdersUpdated);
    on<SwapsUpdated>(_onSwapsUpdated);
    on<TradeBotOrdersUpdated>(_onTradeBotOrdersUpdated);
  }

  final TradingEntitiesBloc _tradingEntitiesBloc;
  final MarketMakerBotOrderListRepository _tradingBotRepository;
  final KomodoDefiSdk _kdfSdk;

  StreamSubscription<KdfUser?>? _authorizationSubscription;
  StreamSubscription<List<MyOrder>>? _myOrdersSubscription;
  StreamSubscription<List<Swap>>? _swapsSubscription;
  StreamSubscription<List<TradePair>>? _tradeBotOrdersSubscription;

  @override
  Future<void> close() async {
    await _authorizationSubscription?.cancel();
    await _myOrdersSubscription?.cancel();
    await _swapsSubscription?.cancel();
    await _tradeBotOrdersSubscription?.cancel();
    return super.close();
  }

  int get tabIndex => state.tabIndex;

  void _onStartListening(
    ListenToOrdersRequested event,
    Emitter<DexTabBarState> emit,
  ) {
    if (_myOrdersSubscription != null) return;
    _authorizationSubscription =
        _kdfSdk.auth.watchCurrentUser().listen((event) {
      if (event != null) {
        add(const TabChanged(0));
      }
    });

    _myOrdersSubscription = _tradingEntitiesBloc.outMyOrders.listen((orders) {
      add(MyOrdersUpdated(orders));
    });

    _swapsSubscription = _tradingEntitiesBloc.outSwaps.listen((swaps) {
      add(SwapsUpdated(swaps));
    });

    // The login refresh can finish before the user first opens Swap.
    add(MyOrdersUpdated(_tradingEntitiesBloc.myOrders));
    add(SwapsUpdated(_tradingEntitiesBloc.swaps));
    _tradingEntitiesBloc.refreshOnView();

    _tradeBotOrdersSubscription = Stream.periodic(const Duration(seconds: 3))
        .asyncMap((_) => _tradingBotRepository.getTradePairs())
        .listen((orders) {
      add(TradeBotOrdersUpdated(orders));
    });
  }

  Future<void> _onStopListening(
    StopListeningToOrdersRequested event,
    Emitter<DexTabBarState> emit,
  ) async {
    await _authorizationSubscription?.cancel();
    _authorizationSubscription = null;

    await _myOrdersSubscription?.cancel();
    _myOrdersSubscription = null;

    await _swapsSubscription?.cancel();
    _swapsSubscription = null;

    await _tradeBotOrdersSubscription?.cancel();
    _tradeBotOrdersSubscription = null;
  }

  FutureOr<void> _onTabChanged(TabChanged event, Emitter<DexTabBarState> emit) {
    // Validate tabIndex to prevent out-of-bounds access
    final int validatedIndex = event.tabIndex.clamp(0, DexListType.values.length - 1).toInt();
    emit(state.copyWith(tabIndex: validatedIndex));
    if (validatedIndex != 0 && _myOrdersSubscription != null) {
      _tradingEntitiesBloc.refreshOnView();
    }
  }

  void _onFilterChanged(FilterChanged event, Emitter<DexTabBarState> emit) {
    emit(
      state.copyWith(
        filters: {
          ...state.filters,
          event.tabType: event.filter!,
        },
      ),
    );
  }

  void _onMyOrdersUpdated(MyOrdersUpdated event, Emitter<DexTabBarState> emit) {
    emit(state.copyWith(
      ordersCount: _tradingEntitiesBloc.myOrders.length,
      ordersStatus: _tradingEntitiesBloc.ordersStatus,
    ));
  }

  void _onSwapsUpdated(SwapsUpdated event, Emitter<DexTabBarState> emit) {
    final swaps = _tradingEntitiesBloc.swaps;
    final completedCount = swaps.where((swap) => swap.isCompleted).length;
    final inProgressCount = swaps.length - completedCount;
    emit(
      state.copyWith(
        historyStatus: _tradingEntitiesBloc.historyStatus,
        inProgressCount: inProgressCount,
        completedCount: completedCount,
      ),
    );
  }

  void _onTradeBotOrdersUpdated(
    TradeBotOrdersUpdated event,
    Emitter<DexTabBarState> emit,
  ) {
    emit(
      state.copyWith(
        tradeBotOrdersCount: event.tradeBotOrders.length,
      ),
    );
  }
}
