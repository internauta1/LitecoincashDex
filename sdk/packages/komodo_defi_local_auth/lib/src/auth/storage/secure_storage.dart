// lib/src/auth/secure_storage.dart

import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:komodo_defi_local_auth/src/auth/wallet_catalog_lock.dart';
import 'package:komodo_defi_types/komodo_defi_type_utils.dart';
import 'package:komodo_defi_types/komodo_defi_types.dart';

/// A fresh record read is required before authenticated work can proceed.
final class WalletRecordBusyException extends AuthException {
  WalletRecordBusyException()
      : super('Wallet identity storage is temporarily busy',
            type: AuthExceptionType.apiConnectionError);
}

abstract class Storage {
  Future<void> write(String key, String value);
  Future<String?> read(String key);
  Future<void> delete(String key);
}

class SecureLocalStorage {
  factory SecureLocalStorage() => _instance;
  SecureLocalStorage._()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(
          encryptedSharedPreferences: true,
          resetOnError: false,
        ),
      );

  @visibleForTesting
  SecureLocalStorage.withStorage(this._storage);

  static final SecureLocalStorage _instance = SecureLocalStorage._();

  final FlutterSecureStorage _storage;

  static const _userPrefix = 'user_';
  static const String _lastActiveWalletNameKey = 'lastActiveWalletName';

  /// Save user data
  Future<void> saveUser(KdfUser user) =>
      withWalletRecordLock(() => _writeUser(user));

  /// Atomically transforms the latest record across local SDK instances and
  /// browser tabs. The synchronous callback must not enter another storage,
  /// auth or catalog operation. Returning the existing record avoids a write.
  Future<KdfUser?> updateUser(
    String walletName,
    KdfUser? Function(KdfUser? current) transform,
  ) => withWalletRecordLock(() async {
    final current = await _readUser(walletName);
    final updated = transform(current);
    if (updated != null && !identical(updated, current)) {
      await _writeUser(updated);
    }
    return updated;
  });

  Future<void> _writeUser(KdfUser user) async {
    final jsonString = user.toJson().toJsonString();
    await _storage.write(
      key: '$_userPrefix${user.walletId.name}',
      value: jsonString,
    );
  }

  /// Get user data
  Future<KdfUser?> getUser(String walletName) =>
      _withWindowsStorageLock(() async {
        if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) {
          return _readUser(walletName);
        }
        // A short Windows sharing violation can occur outside the SDK lock.
        // A busy record cannot supply a fresh identity proof for this call.
        const delays = [75, 150, 300];
        for (var attempt = 0; ; attempt++) {
          try {
            return await _readUser(walletName);
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != 32) rethrow;
            if (attempt == delays.length) {
              throw WalletRecordBusyException();
            }
            await Future<void>.delayed(Duration(milliseconds: delays[attempt]));
          }
        }
      });

  // The Windows backend stores multiple keys in a single encrypted file.
  Future<T> _withWindowsStorageLock<T>(Future<T> Function() body) =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows
          ? withWalletRecordLock(body)
          : body();

  Future<KdfUser?> _readUser(String walletName) async {
    final jsonString = await _storage.read(key: '$_userPrefix$walletName');
    if (jsonString == null) return null;
    return KdfUser.fromJson(jsonFromString(jsonString));
  }

  /// Delete user data
  Future<void> deleteUser(String walletName) => withWalletRecordLock(
    () => _storage.delete(key: '$_userPrefix$walletName'),
  );

  /// Save the last active wallet name
  Future<void> saveLastActiveWalletName(String? walletName) => _withWindowsStorageLock(() async {
    if (walletName == null) {
      await _storage.delete(key: _lastActiveWalletNameKey);
    } else {
      await _storage.write(key: _lastActiveWalletNameKey, value: walletName);
    }
  });

  /// Get the last active wallet name
  Future<String?> getLastActiveWalletName() async {
    return _withWindowsStorageLock(() => _storage.read(key: _lastActiveWalletNameKey));
  }

  /// Clears all secure storage
  Future<void> clearSecureStorage() => withWalletRecordLock(_storage.deleteAll);
}
