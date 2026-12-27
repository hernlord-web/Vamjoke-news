/// Periodic background sync ticker used while the app process is alive.
///
/// The OS-level background worker (Android WorkManager) mirrors the same
/// policy: respect Wi-Fi-only, battery-saver, interval and enabled sources.
library;

import 'dart:async';

class SyncScheduler {
  SyncScheduler({this.tick = const Duration(minutes: 15), required this.onTick});

  final Duration tick;

  /// Called on every tick; should be cheap when nothing is due.
  final Future<void> Function() onTick;

  Timer? _timer;
  bool _running = false;

  bool get running => _running;

  void start() {
    if (_running) return;
    _running = true;
    _timer = Timer.periodic(tick, (_) async {
      try {
        await onTick();
      } catch (_) {
        // A failed tick must never kill the schedule.
      }
    });
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }
}

/// Whether a background sync is allowed right now.
///
/// [now] is the last successful sync time (null when never synced). [intervalDays]
/// is the configured automatic collection period. [wifiOnly] and [onWifi] gate
/// network access; [batterySafe] and [charging] gate battery-heavy work.
bool syncDue({
  required DateTime? lastSync,
  required DateTime now,
  required int intervalDays,
  required bool autoCollect,
  bool wifiOnly = false,
  bool onWifi = true,
  bool batterySafe = false,
  bool charging = true,
}) {
  if (!autoCollect) return false;
  if (wifiOnly && !onWifi) return false;
  if (batterySafe && !charging) return false;
  if (lastSync == null) return true;
  return now.difference(lastSync) >= Duration(hours: 24 * intervalDays.clamp(1, 30));
}
