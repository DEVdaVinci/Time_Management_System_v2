import 'dart:async';
import '../data/alarm_settings_store.dart';
import '../domain/alarm_settings.dart';
import '../domain/pilot_store.dart';
import 'device.dart';

/// Reconcile Android requests whenever a saved plan or session changes.
class CueCoordinator {
  CueCoordinator(this.store, this.device, {this.alarms});
  final PilotStore store;
  final DeviceServices device;
  final AlarmSettingsStore? alarms;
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
        final desired =
            <int, (DateTime, String, String, bool, int, Duration?, bool)>{};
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
            desired[_id(reminder.id)] =
                (at, reminder.title, 'default', false, 1, period, false);
          } else if (at.isAfter(now)) {
            desired[_id(reminder.id)] =
                (at, reminder.title, 'default', false, 1, null, false);
          }
        }
        final sessions = await store.sessions();
        final rules = await alarms?.rules() ?? [];
        for (final rule
            in rules.where((r) => r.enabled && r.kind == AlarmKind.interval)) {
          final repeat = Duration(seconds: rule.delaySeconds);
          var at = rule.anchor;
          if (!at.isAfter(now)) {
            at = at.add(repeat *
                (now.difference(at).inMilliseconds ~/ repeat.inMilliseconds +
                    1));
          }
          desired[_id('preset:${rule.id}')] = (
            at,
            rule.effectiveMessage,
            rule.sound,
            rule.spoken,
            1,
            repeat,
            rule.opensCheckIn
          );
        }
        final presets = calculateAlarmOccurrences(
            rules.where((r) => r.kind != AlarmKind.interval).toList(),
            sessions,
            now,
            horizon: const Duration(days: 3650));
        for (final occurrence in presets) {
          desired[_id(occurrence.key)] = (
            occurrence.at,
            occurrence.message,
            occurrence.sound,
            occurrence.spoken,
            occurrence.priority,
            null,
            occurrence.opensCheckIn
          );
        }
        for (final session in sessions) {
          if (session.mode == 'break' &&
              session.endedAt == null &&
              session.plannedEnd != null &&
              session.plannedEnd!.isAfter(now)) {
            if (!presets.any((cue) =>
                cue.priority == 2 &&
                cue.at.isAtSameMomentAs(session.plannedEnd!))) {
              desired[_id('break:${session.id}')] = (
                session.plannedEnd!,
                'Break ended. Ready to resume?',
                'alarm',
                false,
                2,
                null,
                false
              );
            }
          }
        }
        // Reconcile the persisted native queue as well as in-process state.
        for (final id in {..._scheduled, ...await device.pendingCueIds()}) {
          if (!desired.containsKey(id)) await device.cancelCue(id);
        }
        final errors = <String>[];
        for (final entry in desired.entries) {
          if (!entry.value.$1.isAfter(DateTime.now())) continue;
          try {
            final exact = await device.scheduleCue(
                entry.key, entry.value.$1, entry.value.$2,
                sound: entry.value.$3,
                spoken: entry.value.$4,
                opensCheckIn: entry.value.$7,
                priority: entry.value.$5,
                repeat: entry.value.$6);
            if (!exact) errors.add('Some alarms use approximate timing.');
          } catch (_) {
            errors.add('A time cue could not be scheduled.');
          }
        }
        _scheduled
          ..clear()
          ..addAll(desired.keys);
        lastError = errors.isEmpty ? null : errors.toSet().join(' ');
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
