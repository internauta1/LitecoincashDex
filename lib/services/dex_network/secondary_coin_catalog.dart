// KDF 3 requires the EVM chain ID inside the tagged ETH protocol.
// Startup can supply the flattened KDF 2 representation used on 8762.
List<dynamic> secondaryCoinCatalog(List<dynamic> coins) => [
  for (final coin in coins) _secondaryCoin(coin),
];

dynamic _secondaryCoin(dynamic coin) {
  if (coin is! Map) return coin;
  final protocol = coin['protocol'];
  if (protocol is! Map || protocol['type'] != 'ETH') return coin;
  final data = protocol['protocol_data'];
  if (data != null && data is! Map) {
    throw FormatException('Invalid EVM protocol data');
  }
  final rootId = coin['chain_id'];
  final nestedId = data?['chain_id'];
  final chainId = nestedId ?? rootId;
  if (chainId is! int ||
      chainId <= 0 ||
      (rootId != null && rootId != chainId)) {
    throw FormatException('Invalid EVM chain identifier');
  }
  if (nestedId != null) return coin;
  return {
    ...coin,
    'protocol': {
      ...protocol,
      'protocol_data': {if (data is Map) ...data, 'chain_id': chainId},
    },
  };
}
