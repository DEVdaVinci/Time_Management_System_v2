import 'dart:async';
import '../domain/pilot_store.dart';
import 'device.dart';

/// Reconcile Android requests whenever a saved plan or session changes.
class CueCoordinator {
  CueCoordinator(this.store, this.device);
  final PilotStore store;
  final DeviceServices device;
  StreamSubscription<void>? _subscription;
  Future<void> _tail = Future.value();
  final Set<int> _scheduled = {};
  String? lastError;

  void start() {
    _subscription = store.changes.listen((_) => refresh());
    refresh();
  }

  Future<void> refresh() {
    _tail = _tail.then((_) async {
      try {
        final now = DateTime.now();
        final desired = <int, (DateTime, String)>{};
        for (final reminder in await store.reminders()) {
          if (!reminder.enabled) continue;
          var at = reminder.dueAt;
          final interval = reminder.intervalMinutes;
          if (interval != null && interval > 0) {
            final period = Duration(minutes: interval);
            if (!at.isAfter(now)) {
              final n =
                  now.difference(at).inMilliseconds ~/ period.inMilliseconds +
                      1;
              at = at.add(period * n);
            }
            for (var i = 0; i < 100; i++) {
              final occurrence = at.add(period * i);
              if (occurrence.isAfter(now.add(const Duration(days: 1)))) break;
              desired[_id(
                      '${reminder.id}: ${occurrence.millisecondsSinceEpoch}')] =
                  (occurrence, reminder.title);
            }
          } else if (at.isAfter(now)) {
            desired[_id(reminder.id)] = (at, reminder.title);
          }
        }
        for (final session in await store.sessions()) {
          if (session.mode == 'break' &&
              session.endedAt == null &&
              session.plannedEnd != null &&
              session.plannedEnd!.isAfter(now)) {
            desired[_id('break:${session.id}')] =
                (session.plannedEnd!, 'Break ended. Ready to resume?');
          }
        }
        // Reconcile the persisted native queue as well as in-process state.
        for (final id in {..._scheduled, ...await device.pendingCueIds()}) {
          if (!desired.containsKey(id)) await device.cancelCue(id);
        }
        for (final entry in desired.entries) {
          await device.scheduleCue(entry.key, entry.value.$1, entry.value.$2);
        }
        _scheduled
          ..clear()
          ..addAll(desired.keys);
        lastError = null;
      } catch (error) {
        lastError = error.toString();
      }
    });
    return _tail;
  }

  static int _id(String value) {
    var hash = 2166136261;
    for (final code in value.codeUnits) {
      hash = ((hash ^ code) * 16777619) & 0x7fffffff;
    }
    return hash;
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    await _tail;
  }
}
