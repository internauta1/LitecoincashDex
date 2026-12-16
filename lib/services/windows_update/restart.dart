import 'dart:async';
import 'package:flutter_window_close/flutter_window_close.dart';
import '../dex_network/network_session.dart';
import 'release.dart';

/// Only the normal Windows close handler may authorise the waiting installer.
class UpdateRestart {
  static Future<void> Function()? _commit;
  static bool get pending => _commit != null;

  static Future<void> request(Future<void> Function() commit) async {
    if (pending) throw const UpdateProblem('An update is already pending.');
    final session = DexNetworkSession.instance;
    await session.reserveUpdate();
    final ready = Completer<void>();
    _commit = commit;
    _result = ready;
    try {
      await FlutterWindowClose.closeWindow();
      await ready.future.timeout(const Duration(seconds: 90));
    } finally {
      _result = null;
      _commit = null;
      session.releaseUpdate();
    }
  }

  static Completer<void>? _result;
  static bool _finishing = false;
  static Future<bool> finish(Future<bool> Function() close) async {
    final commit = _commit, result = _result;
    if (_finishing || commit == null || result == null) return false;
    _finishing = true;
    try {
      if (!await close() || _commit != commit)
        throw StateError('Shutdown failed');
      await commit();
      result.complete();
      return true;
    } catch (_) {
      if (!result.isCompleted)
        result.completeError(
          const UpdateProblem(
            'Could not close safely. Update cancelled. Close the wallet normally and try again.',
          ),
        );
      return false;
    } finally {
      _finishing = false;
    }
  }
}
