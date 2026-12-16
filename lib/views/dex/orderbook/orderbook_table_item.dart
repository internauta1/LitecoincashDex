import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:web_dex/blocs/trading_entities_bloc.dart';
import 'package:web_dex/model/trading_entity_id.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:app_theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:web_dex/generated/codegen_loader.g.dart';
import 'package:web_dex/model/orderbook/order.dart';
import 'package:web_dex/shared/utils/formatters.dart';
import 'package:komodo_ui_kit/komodo_ui_kit.dart';

class OrderbookTableItem extends StatefulWidget {
  const OrderbookTableItem(
    this.order, {
    super.key,
    required this.volumeFraction,
    this.isSelected = false,
    this.isOwnOrder = false,
    this.onClick,
  });

  final Order order;
  final double volumeFraction;
  final bool isSelected;
  final bool isOwnOrder;
  final Function(Order)? onClick;

  @override
  State<OrderbookTableItem> createState() => _OrderbookTableItemState();
}

class _OrderbookTableItemState extends State<OrderbookTableItem> {
  double _scale = 0.1;
  static const _style = TextStyle(fontSize: 11, fontWeight: FontWeight.w500);
  bool get _isPreview => widget.order.uuid == orderPreviewUuid;
  bool get _isOwnOrder => !_isPreview && widget.isOwnOrder;
  Color get _color => _isPreview || _isOwnOrder
      ? theme.custom.targetColor
      : widget.order.direction == OrderDirection.ask
      ? theme.custom.asksColor
      : theme.custom.bidsColor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _scale = 1;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isPreview) {
      return AnimatedScale(
        duration: const Duration(milliseconds: 200),
        scale: _scale,
        child: _buildItem(),
      );
    }

    return _buildItem();
  }

  int? _hoverGeneration;
  bool _pending = false;

  Widget _buildItem() {
    final id = normalizeTradingEntityUuid(widget.order.uuid);
    if (!_isOwnOrder || id == null) return _buildRow();
    final market = DexNetworkSession.instance;
    final generation = _hoverGeneration;
    final trading = generation == null
        ? null
        : context.read<TradingEntitiesBloc?>();
    final show =
        generation != null &&
        market.canSubmit(generation) &&
        trading != null &&
        trading.canCancelOrder(id);
    return MouseRegion(
      onEnter: (_) => setState(() => _hoverGeneration = market.generation),
      onExit: (_) => setState(() => _hoverGeneration = null),
      child: Row(
        children: [
          Expanded(child: _buildRow()),
          if (_pending)
            const SizedBox.square(
              dimension: 21,
              child: Center(child: UiSpinner(width: 12, height: 12)),
            )
          else if (show)
            Tooltip(
              message: LocaleKeys.cancelOrder.tr(),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: ValueKey('cancel-book-$id'),
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => _cancel(trading, id, generation),
                  child: SizedBox.square(
                    dimension: 21,
                    child: Icon(
                      Icons.close,
                      size: 16,
                      color: theme.custom.asksColor,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _cancel(
    TradingEntitiesBloc trading,
    String id,
    int generation,
  ) async {
    final market = DexNetworkSession.instance;
    if (_pending ||
        !_isOwnOrder ||
        normalizeTradingEntityUuid(widget.order.uuid) != id ||
        !market.canSubmit(generation) ||
        !trading.canCancelOrder(id)) {
      return;
    }
    setState(() => _pending = true);
    try {
      final error = await trading.cancelOrder(id);
      if (mounted && error != null && market.canSubmit(generation)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error)));
      }
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  Widget _buildRow() {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: widget.onClick == null || _isPreview
            ? null
            : () {
                widget.onClick!(widget.order);
              },
        child: Stack(
          alignment: Alignment.centerRight,
          clipBehavior: Clip.none,
          children: [
            _buildPointerIfNeeded(),
            _buildChartBar(),
            _buildTextData(),
          ],
        ),
      ),
    );
  }

  Widget _buildPointerIfNeeded() {
    if (_isOwnOrder) {
      return Positioned(
        left: 2,
        child: Tooltip(
          message: LocaleKeys.orderbookOwnOrder.tr(),
          child: Icon(Icons.circle, size: 4, color: _color),
        ),
      );
    }

    if (_isPreview || widget.isSelected) {
      return Positioned(
        left: 0,
        child: Icon(Icons.forward, size: 8, color: _color),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildChartBar() {
    return FractionallySizedBox(
      widthFactor: widget.volumeFraction,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 21),
        child: Container(color: _color.withValues(alpha: 0.1)),
      ),
    );
  }

  Widget _buildTextData() {
    return Container(
      decoration: BoxDecoration(
        border: _isPreview
            ? Border(
                bottom: BorderSide(
                  width: 0.5,
                  color: _color.withValues(alpha: 0.3),
                ),
                top: BorderSide(
                  width: 0.5,
                  color: _color.withValues(alpha: 0.3),
                ),
              )
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.max,
        children: [
          const SizedBox(width: 10),
          Expanded(
            child: AutoScrollText(
              text: widget.order.price.toDouble().toStringAsFixed(8),
              style: _style.copyWith(color: _color),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            formatAmt(widget.order.maxVolume.toDouble()),
            style: _style.copyWith(color: _isPreview ? _color : null),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}
