import 'dart:async';

import 'package:sqlite3/sqlite3.dart';

/// Runs [body] inside a `BEGIN IMMEDIATE ... COMMIT` write transaction,
/// guarding `ROLLBACK` with an autocommit check so an already-rolled-back
/// transaction never masks the original exception.
T runImmediateWriteTransaction<T>(Database db, T Function() body) {
  db.execute('BEGIN IMMEDIATE;');
  try {
    final result = body();
    db.execute('COMMIT;');
    return result;
  } catch (_) {
    if (!db.autocommit) {
      db.execute('ROLLBACK;');
    }
    rethrow;
  }
}

/// Broadcast change notifier that coalesces synchronous bursts within a
/// microtask and throttles rapid asynchronous bursts to at most one leading
/// and one trailing event per [throttleWindow].
class CoalescedChangeNotifier {
  CoalescedChangeNotifier({
    this.throttleWindow = const Duration(milliseconds: 100),
  });

  final Duration throttleWindow;
  StreamController<void> _controller = StreamController<void>.broadcast();
  bool _microtaskPending = false;
  bool _pendingWhileThrottled = false;
  Timer? _cooldownTimer;

  Stream<void> get stream => _controller.stream;
  bool get isClosed => _controller.isClosed;

  /// Ensures the underlying stream controller is open, recreating it if
  /// this notifier was previously closed.
  void reopenIfClosed() {
    if (_controller.isClosed) {
      _controller = StreamController<void>.broadcast();
      _microtaskPending = false;
      _pendingWhileThrottled = false;
      _cooldownTimer?.cancel();
      _cooldownTimer = null;
    }
  }

  /// Schedules a coalesced change notification.
  void notify() {
    if (_controller.isClosed) return;

    if (_cooldownTimer != null) {
      _pendingWhileThrottled = true;
      return;
    }

    if (_microtaskPending) return;
    _microtaskPending = true;

    scheduleMicrotask(() {
      _microtaskPending = false;
      if (_controller.isClosed) return;
      _controller.add(null);
      if (throttleWindow > Duration.zero) {
        _startCooldown();
      }
    });
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    _cooldownTimer = Timer(throttleWindow, _onCooldownExpired);
  }

  void _onCooldownExpired() {
    _cooldownTimer = null;
    if (_controller.isClosed) return;
    if (_pendingWhileThrottled) {
      _pendingWhileThrottled = false;
      _controller.add(null);
      if (throttleWindow > Duration.zero) {
        _startCooldown();
      }
    }
  }

  /// Cancels any pending throttle timer and closes the broadcast stream.
  void close() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _microtaskPending = false;
    _pendingWhileThrottled = false;
    if (!_controller.isClosed) {
      _controller.close();
    }
  }
}
