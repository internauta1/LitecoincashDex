import 'package:komodo_defi_types/komodo_defi_types.dart' show PubkeyInfo;
import 'package:rational/rational.dart';
import 'network_operations.dart';

bool isTestMarketPair(Object? base, Object? rel) =>
    (base == 'DOC' && rel == 'MARTY') || (base == 'MARTY' && rel == 'DOC');

const manualTradingCoins = {'LCC', 'LCC-segwit', 'LTC', 'LTC-segwit', 'VAL'};

Set<String> _tradableHdCoins = {};
bool supportsManualPair(Object? base, Object? rel) =>
    base != rel &&
    _tradableHdCoins.contains(base) &&
    _tradableHdCoins.contains(rel);

Set<String> _catalogueHdCoins = {};
bool supportsMarketAddresses(Object? ticker) =>
    manualTradingCoins.contains(ticker) || _catalogueHdCoins.contains(ticker);

void configureMarketAddresses(Object? catalogue) {
  final coins = catalogue is List ? catalogue.whereType<Map>() : <Map>[];
  final platforms = <String>{};
  final supported = <String>{};
  for (final coin in coins) {
    final symbol = coin['coin'];
    final protocol = coin['protocol'];
    if (symbol is! String ||
        protocol is! Map ||
        coin['derivation_path'] is! String)
      continue;
    if (protocol['type'] == 'ETH') platforms.add(symbol);
    if (protocol['type'] == 'ETH' || protocol['type'] == 'UTXO')
      supported.add(symbol);
  }
  for (final coin in coins) {
    final protocol = coin['protocol'];
    if (protocol is! Map || protocol['type'] != 'ERC20') continue;
    final data = protocol['protocol_data'];
    final symbol = coin['coin'];
    if (symbol is String && data is Map && platforms.contains(data['platform']))
      supported.add(symbol);
  }
  _catalogueHdCoins = supported;
  final walletOnly = {
    for (final coin in coins)
      if (coin['wallet_only'] == true) coin['coin'],
  };
  _tradableHdCoins = {
    for (final coin in coins)
      if (supported.contains(coin['coin']) &&
          !walletOnly.contains(coin['coin']) &&
          !(coin['protocol'] is Map &&
              coin['protocol']['type'] == 'ERC20' &&
              walletOnly.contains(
                coin['protocol']['protocol_data']['platform'],
              )))
        coin['coin'] as String,
  };
}

int marketAddressIndex(DexNetwork network) =>
    network == DexNetwork.komodo ? 0 : 1;

// Use account zero and its external chain. Display order can change with balance.
final _marketPath = RegExp(r"^m/[0-9]+'/[0-9]+'/0'/0/([01])$");

DexNetwork? marketForAddress(String ticker, String? path) {
  if (!supportsMarketAddresses(ticker) || path == null) return null;
  final match = _marketPath.firstMatch(path);
  if (match == null) return null;
  return match[1] == '0' ? DexNetwork.komodo : DexNetwork.gleec;
}

bool withinAssignedMarketBalance(
  List<PubkeyInfo> keys,
  String ticker,
  DexNetwork network,
  Rational max,
) {
  final singleAddress = keys.length == 1 && keys.single.derivationPath == null;
  final assigned = singleAddress && network == DexNetwork.komodo
      ? keys
      : keys.where(
          (key) => marketForAddress(ticker, key.derivationPath) == network,
        );
  if (assigned.length != 1) return false;
  return max >= Rational.zero &&
      max <= Rational.parse(assigned.single.balance.spendable.toString());
}
