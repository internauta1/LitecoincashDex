import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/common/screen.dart';
import 'package:web_dex/model/swap.dart';
import 'package:web_dex/model/trading_entities_filter.dart';
import 'package:web_dex/views/dex/dex_helpers.dart';
import 'package:web_dex/views/dex/entities_list/common/dex_empty_list.dart';
import 'package:web_dex/views/dex/entities_list/common/dex_error_message.dart';
import 'package:web_dex/views/dex/entities_list/history/history_item.dart';
import 'package:web_dex/views/dex/entities_list/history/history_list_header.dart';

import 'swap_history_sort_mixin.dart';

class HistoryList extends StatefulWidget {
  const HistoryList({
    super.key,
    this.filter,
    required this.onItemClick,
    this.entitiesFilterData,
    this.onFilterChange,
  });

  final bool Function(Swap)? filter;
  final Function(Swap) onItemClick;
  final TradingEntitiesFilter? entitiesFilterData;
  final VoidCallback? onFilterChange;

  @override
  State<HistoryList> createState() => _HistoryListState();
}

class _HistoryListState extends State<HistoryList>
    with SwapHistorySortingMixin {
  final _mainScrollController = ScrollController();

  SortData<HistoryListSortType> _sortData = const SortData<HistoryListSortType>(
    sortDirection: SortDirection.none,
    sortType: HistoryListSortType.none,
  );

  StreamSubscription<List<Swap>>? _swapsSubscription;
  List<Swap> _processedSwaps = [];

  List<Swap> _unprocessedSwaps = [];

  MarketReadStatus _status = MarketReadStatus.loading;

  @override
  void initState() {
    super.initState();
    final bloc = context.read<TradingEntitiesBloc>();
    // The broadcast stream does not replay the data already used by the tab
    // counter. Read that same session-scoped snapshot on the very first frame.
    _swapsSubscription = bloc.outSwaps.listen((_) {
      if (_status == bloc.historyStatus &&
          listEquals(_unprocessedSwaps, bloc.swaps)) {
        return;
      }
      setState(() => _readHistory(bloc));
    });
    _readHistory(bloc);
  }

  void _readHistory(TradingEntitiesBloc bloc) {
    _status = bloc.historyStatus;
    _unprocessedSwaps = bloc.swaps;
    _processSwapFilters();
  }

  @override
  Widget build(BuildContext context) {
    if (_status == MarketReadStatus.unavailable) {
      return const DexErrorMessage(
        message: 'Swap history is unavailable. Retrying automatically.',
      );
    }

    if (_status == MarketReadStatus.loading) {
      return const Center(child: UiSpinner(width: 26, height: 26));
    }

    if (_processedSwaps.isEmpty) {
      if (_status == MarketReadStatus.stale) {
        return const DexErrorMessage(message: 'Could not refresh swap history. Retrying automatically.');
      }
      return DexEmptyList(
        testProfileItem: _unprocessedSwaps.any((swap) => swap.isCompleted)
            ? null
            : 'completed swaps',
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_status == MarketReadStatus.stale)
          const Text('Showing the last swap history. Retrying automatically.'),
        if (!isMobile)
          HistoryListHeader(sortData: _sortData, onSortChange: _onSortChange),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: isMobile ? 0 : 10.0),
            child: DexScrollbar(
              isMobile: isMobile,
              scrollController: _mainScrollController,
              child: ListView.builder(
                key: const Key('swap-history-list-list-view'),
                shrinkWrap: false,
                controller: _mainScrollController,
                itemBuilder: (BuildContext context, int index) {
                  final Swap swap = _processedSwaps[index];

                  return HistoryItem(
                    key: Key('swap-item-${swap.uuid}'),
                    swap,
                    onClick: () => widget.onItemClick(swap),
                  );
                },
                itemCount: _processedSwaps.length,
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _onSortChange(SortData<HistoryListSortType> sortData) {
    setState(() {
      _sortData = sortData;
      _processSwapFilters();
    });
  }

  void _processSwapFilters() {
    if (_status == MarketReadStatus.loading ||
        _status == MarketReadStatus.unavailable) {
      _processedSwaps = [];
      return;
    }
    Iterable<Swap> completedSwaps = _unprocessedSwaps.where(
      (swap) => swap.isCompleted,
    );

    if (widget.filter != null) {
      completedSwaps = completedSwaps.where(widget.filter!);
    }

    final entitiesFilterData = widget.entitiesFilterData;

    final filteredSwaps = entitiesFilterData != null
        ? applyFiltersForSwap(completedSwaps.toList(), entitiesFilterData)
        : completedSwaps.toList();

    _processedSwaps = sortSwaps(context, filteredSwaps, sortData: _sortData);
  }

  @override
  void didUpdateWidget(covariant HistoryList oldWidget) {
    super.didUpdateWidget(oldWidget);

    final didFiltersChange =
        oldWidget.filter != widget.filter ||
        oldWidget.entitiesFilterData != widget.entitiesFilterData;

    if (didFiltersChange) {
      _processSwapFilters();
    }
  }

  @override
  void dispose() {
    _swapsSubscription?.cancel();
    _mainScrollController.dispose();
    super.dispose();
  }
}
