import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// The Windows package enables token trading only with its two verified engines.
class TokenSwapGuard {
  static bool get verifiedTokenPayments =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.windows &&
      const bool.fromEnvironment('LCC_NEXT_WINDOWS_8762') &&
      const bool.fromEnvironment('LCC_NEXT_VERIFIED_TOKEN_PAYMENTS');
  static const message =
      'New EVM token orders are paused pending a swap engine security update.';
  static const _unknown = 'Cannot verify the trading asset protocol.';
  final _allowed = <String>{};

  final _tokens = <String>{};

  void configure(Object? catalogue) {
    _allowed.clear();
    _tokens.clear();
    if (catalogue is! List) return;
    final rejected = <String>{};
    for (final entry in catalogue.whereType<Map>()) {
      final id = entry['coin'];
      if (id is! String || id.isEmpty) continue;
      final protocol = entry['protocol'];
      if (protocol is Map && protocol['type'] == 'ERC20') {
        _tokens.add(id);
        if (verifiedTokenPayments) {
          _allowed.add(id);
          continue;
        }
      }
      if (protocol is Map &&
          const {
            'UTXO',
            'ETH',
            'QTUM',
            'QRC20',
            'BCH',
            'SLP',
            'ZHTLC',
            'TENDERMINT',
            'TENDERMINTTOKEN',
            'TRX',
            'TRC20',
            'SIA',
            'LIGHTNING',
          }.contains(protocol['type'])) {
        _allowed.add(id);
      } else {
        rejected.add(id);
      }
    }
    _allowed.removeAll(rejected);
  }

  void check(Map<String, dynamic> request) {
    void pair(Map fields) {
      if (!verifiedTokenPayments &&
          (_tokens.contains(fields['base']) || _tokens.contains(fields['rel'])))
        throw StateError(message);
      if (!_allowed.contains(fields['base']) ||
          !_allowed.contains(fields['rel'])) {
        throw StateError(_unknown);
      }
    }

    switch (request['method']) {
      case 'buy':
      case 'sell':
      case 'setprice':
        final params = request['params'];
        if (params == null ||
            request.containsKey('base') ||
            request.containsKey('rel'))
          pair(request);
        if (params != null) {
          if (params is! Map) throw StateError(_unknown);
          pair(params);
        }
      case 'start_swap':
      case 'update_maker_order':
        // These operations do not establish the underlying pair by UUID.
        throw StateError(_unknown);
      case 'start_simple_market_maker_bot':
        final params = request['params'];
        final cfg = params is Map ? params['cfg'] : null;
        if (cfg is! Map || cfg.isEmpty) throw StateError(_unknown);
        for (final entry in cfg.values) {
          if (entry is! Map) throw StateError(_unknown);
          if (entry['enable'] != false) pair(entry);
        }
    }
  }
}
