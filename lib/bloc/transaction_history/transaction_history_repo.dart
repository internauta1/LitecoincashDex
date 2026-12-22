import 'dart:async';

import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';
import 'package:logging/logging.dart';

/// Throws [TransactionFetchException] if the transaction history could not be
/// fetched.
abstract class TransactionHistoryRepo {
  Future<List<Transaction>?> fetch(AssetId assetId);
  Future<List<Transaction>> fetchCompletedTransactions(AssetId assetId);
}

class SdkTransactionHistoryRepository implements TransactionHistoryRepo {
  SdkTransactionHistoryRepository({required KomodoDefiSdk sdk}) : _sdk = sdk;
  final KomodoDefiSdk _sdk;
  final Logger _logger = Logger('SdkTransactionHistoryRepository');

  // The overview and the two charts start together. Share only the pending
  // page, never a result across logins (even into the same wallet).
  final _pending =
      <(AuthSessionContext, AssetId, String?), Future<List<Transaction>>>{};

  @override
  Future<List<Transaction>?> fetch(AssetId assetId, {String? fromId}) async {
    final session = await _sdk.auth.captureSessionContext();
    _sdk.auth.ensureSessionContextCurrent(session);
    final key = (session, assetId, fromId);
    final read = _pending.putIfAbsent(key, () => _readPage(assetId, fromId));
    try {
      final result = await read;
      _sdk.auth.ensureSessionContextCurrent(session);
      return List<Transaction>.of(result);
    } finally {
      if (identical(_pending[key], read)) _pending.remove(key);
    }
  }

  Future<List<Transaction>> _readPage(AssetId assetId, String? fromId) async {
    final asset = _sdk.assets.available[assetId];
    if (asset == null) {
      throw TransactionFetchException('Asset $assetId not found');
    }

    try {
      final transactionHistory = await _sdk.transactions.getTransactionHistory(
        asset,
        pagination: fromId == null
            ? const PagePagination(
                pageNumber: 1,
                // TODO: Handle cases with more than 2000 transactions and/or
                // adopt a pagination strategy. Migrate form
                itemsPerPage: 2000,
              )
            : TransactionBasedPagination(fromId: fromId, itemCount: 2000),
      );
      return transactionHistory.transactions;
    } catch (e) {
      if (e is WalletChangedDisconnectException || e is AuthException) rethrow;
      // Only fixed classifications, never provider bodies, URLs or addresses.
      final failure = e is HistoryProviderException ? e : null;
      final reason = failure?.reason.name ?? 'local';
      final status = failure?.statusCode;
      _logger.warning(
        'Transaction history request failed ($reason${status == null ? '' : ', HTTP $status'})',
      );
      throw TransactionFetchException(
        'Transaction history is unavailable. Try again later.',
        providerFailure: failure,
      );
    }
  }

  /// Fetches transactions for the provided [coin] where the transaction
  /// timestamp is not 0 (transaction is completed and/or confirmed).
  @override
  Future<List<Transaction>> fetchCompletedTransactions(AssetId assetId) async {
    final result = await fetch(assetId);
    if (result == null) {
      throw TransactionFetchException('Transaction history is unavailable.');
    }
    final List<Transaction> transactions = List<Transaction>.of(result)
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp))
      ..removeWhere(
        (transaction) =>
            transaction.timestamp == DateTime.fromMillisecondsSinceEpoch(0),
      );
    return transactions;
  }
}

class TransactionFetchException implements Exception {
  TransactionFetchException(this.message, {this.providerFailure});
  final String message;
  final HistoryProviderException? providerFailure;
  @override
  String toString() => 'Transaction history is unavailable';
}
