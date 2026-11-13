import 'dart:async';

/// Invalidates display-only work when its owner changes or clears the session.
/// This does not cancel or bypass any SDK identity/security checks.
class ReadRequestScope {
  bool _cancelled = false;
  final Set<Timer> _timers = {};
  final Set<Completer<void>> _waiters = {};

  bool get isCancelled => _cancelled;

  void check() {
    if (_cancelled) throw const StaleReadRequest();
  }

  void cancel() {
    _cancelled = true;
    for (final timer in _timers) {
      timer.cancel();
    }
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _timers.clear();
    _waiters.clear();
  }

  Future<void> wait(Duration duration) async {
    check();
    final waiter = Completer<void>();
    final timer = Timer(duration, waiter.complete);
    _waiters.add(waiter);
    _timers.add(timer);
    await waiter.future;
    _waiters.remove(waiter);
    _timers.remove(timer);
    check();
  }
}

class StaleReadRequest implements Exception {
  const StaleReadRequest();
}
