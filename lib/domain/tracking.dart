import 'dart:convert';

import 'pilot_store.dart';

/// An ongoing action, independent of the legacy single active work/break session.
class CurrentActivity {
  const CurrentActivity(
      {required this.id,
      required this.title,
      required this.startedAt,
      this.taskId,
      this.definitionId,
      this.context = 'active',
      this.performedSteps = const [],
      this.customTitle,
      this.notes = ''});
  final List<String> performedSteps;
  final bool? customTitle;
  final String id, title, context, notes;
  final String? taskId, definitionId;
  final DateTime startedAt;
  bool get provisional => taskId == null && definitionId == null;
  Row toRow() => {
        'id': id,
        'title': title,
        'startedAt': stamp(startedAt),
        'taskId': taskId,
        'definitionId': definitionId,
        'context': context,
        'performedSteps':
            performedSteps.isEmpty ? null : jsonEncode(performedSteps),
        'customTitle': customTitle == null
            ? null
            : customTitle!
                ? 1
                : 0,
        'notes': notes
      };
  factory CurrentActivity.fromRow(Row r) => CurrentActivity(
      id: r['id'] as String,
      title: r['title'] as String,
      startedAt: time(r['startedAt']),
      taskId: r['taskId'] as String?,
      definitionId: r['definitionId'] as String?,
      context: r['context'] as String,
      performedSteps: readPerformedSteps(r),
      customTitle: readCustomTitle(r),
      notes: r['notes'] as String);
}

enum SleepEventKind { bedtime, wake, interruption, resume, cancelBedtime }

class SleepEvent {
  const SleepEvent(
      {required this.id,
      required this.kind,
      required this.at,
      this.notes = ''});
  final String id, notes;
  final SleepEventKind kind;
  final DateTime at;
  Row toRow() => {'id': id, 'kind': kind.name, 'at': stamp(at), 'notes': notes};
  factory SleepEvent.fromRow(Row r) => SleepEvent(
      id: r['id'] as String,
      kind: SleepEventKind.values.byName(r['kind'] as String),
      at: time(r['at']),
      notes: r['notes'] as String);
}

class SleepInterruption {
  const SleepInterruption(this.start, [this.end]);
  final DateTime start;
  final DateTime? end;
}

class SleepSession {
  const SleepSession(
      {required this.id,
      required this.bedtime,
      this.wakeAt,
      this.interruptions = const [],
      this.canceled = false,
      this.canceledAt});
  final String id;
  final DateTime bedtime;
  final DateTime? wakeAt, canceledAt;
  final List<SleepInterruption> interruptions;
  final bool canceled;
  bool get isActive => wakeAt == null && !canceled;
  Duration? get sleepDuration =>
      wakeAt == null || canceled ? null : durationThrough(wakeAt!);
  Duration durationThrough(DateTime through) {
    if (canceled || !through.isAfter(bedtime)) return Duration.zero;
    final until =
        wakeAt != null && wakeAt!.isBefore(through) ? wakeAt! : through;
    var duration = until.difference(bedtime);
    for (final interruption in interruptions) {
      if (!interruption.start.isBefore(until)) continue;
      final end = interruption.end != null && interruption.end!.isBefore(until)
          ? interruption.end!
          : until;
      if (end.isAfter(interruption.start)) {
        duration -= end.difference(interruption.start);
      }
    }
    return duration.isNegative ? Duration.zero : duration;
  }
}

/// Validates chronology and derives sessions from the event ledger. A wake
/// during an interruption ends the interruption at wake. Cancel preserves the
/// canceled bedtime as a historical event but it creates no sleep duration.
List<SleepSession> deriveSleepSessions(List<SleepEvent> events) {
  final result = <SleepSession>[];
  final ids = <String>{};
  SleepEvent? previous;
  SleepEvent? bedtime;
  final interruptions = <SleepInterruption>[];
  bool interrupted() =>
      interruptions.isNotEmpty && interruptions.last.end == null;
  void closeInterruption(DateTime at) {
    if (interrupted()) {
      final old = interruptions.removeLast();
      interruptions.add(SleepInterruption(old.start, at));
    }
  }

  for (final event in events) {
    if (event.id.trim().isEmpty || !ids.add(event.id)) {
      throw ArgumentError('Invalid sleep event identity.');
    }
    if (previous != null && event.at.isBefore(previous.at)) {
      throw ArgumentError('Sleep events must be chronological.');
    }
    previous = event;
    switch (event.kind) {
      case SleepEventKind.bedtime:
        if (bedtime != null) throw StateError('A bedtime is already active.');
        bedtime = event;
        interruptions.clear();
      case SleepEventKind.interruption:
        if (bedtime == null || interrupted()) {
          throw StateError('No uninterrupted sleep to interrupt.');
        }
        interruptions.add(SleepInterruption(event.at));
      case SleepEventKind.resume:
        if (bedtime == null || !interrupted()) {
          throw StateError('No sleep interruption to resume.');
        }
        closeInterruption(event.at);
      case SleepEventKind.wake:
        if (bedtime == null) {
          // A standalone wake anchors a new waking day without fabricating
          // an unrecorded bedtime.
          break;
        }
        if (!event.at.isAfter(bedtime.at)) {
          throw ArgumentError('Wake must follow bedtime.');
        }
        closeInterruption(event.at);
        result.add(SleepSession(
            id: bedtime.id,
            bedtime: bedtime.at,
            wakeAt: event.at,
            interruptions: List.unmodifiable(interruptions)));
        bedtime = null;
        interruptions.clear();
      case SleepEventKind.cancelBedtime:
        if (bedtime == null) throw StateError('No active bedtime to cancel.');
        closeInterruption(event.at);
        result.add(SleepSession(
            id: bedtime.id,
            bedtime: bedtime.at,
            canceled: true,
            canceledAt: event.at,
            interruptions: List.unmodifiable(interruptions)));
        bedtime = null;
        interruptions.clear();
    }
  }
  if (bedtime != null) {
    result.add(SleepSession(
        id: bedtime.id,
        bedtime: bedtime.at,
        interruptions: List.unmodifiable(interruptions)));
  }
  return result;
}

class WakingDay {
  const WakingDay({required this.id, required this.start, this.end});
  final String id;
  final DateTime start;
  final DateTime? end;
  Duration durationThrough(DateTime through) {
    final until = end != null && end!.isBefore(through) ? end! : through;
    return until.isAfter(start) ? until.difference(start) : Duration.zero;
  }
}

List<WakingDay> deriveWakingDays(List<SleepEvent> events, {DateTime? through}) {
  final cutoff = through ?? DateTime.now();
  final relevant = events.where((e) => !e.at.isAfter(cutoff)).toList();
  final sessions =
      deriveSleepSessions(relevant).where((s) => !s.canceled).toList();
  final wakes = relevant.where((e) => e.kind == SleepEventKind.wake).toList();
  return [
    for (var i = 0; i < wakes.length; i++)
      WakingDay(
          id: wakes[i].id,
          start: wakes[i].at,
          end: _earliest(
              sessions
                  .where((s) => !s.bedtime.isBefore(wakes[i].at))
                  .map((s) => s.bedtime)
                  .firstOrNull,
              i + 1 < wakes.length ? wakes[i + 1].at : null))
  ];
}

DateTime? _earliest(DateTime? first, DateTime? second) => first == null
    ? second
    : second == null || first.isBefore(second)
        ? first
        : second;

enum TrackingDayMode { calendar, waking }

class TrackingPreferences {
  const TrackingPreferences(
      {this.dayMode = TrackingDayMode.calendar,
      this.compact = true,
      this.intervalMinutes = 15,
      this.reminderEnabled = true,
      this.defaultEndCurrent = true});
  final TrackingDayMode dayMode;
  final bool compact, reminderEnabled, defaultEndCurrent;
  final int intervalMinutes;
  Row toRow() => {
        'dayMode': dayMode.name,
        'compact': compact,
        'intervalMinutes': intervalMinutes,
        'reminderEnabled': reminderEnabled,
        'defaultEndCurrent': defaultEndCurrent
      };
  factory TrackingPreferences.fromRow(Row r) => TrackingPreferences(
      dayMode: TrackingDayMode.values.byName(r['dayMode'] as String),
      compact: r['compact'] as bool,
      intervalMinutes: r['intervalMinutes'] as int,
      reminderEnabled: r['reminderEnabled'] as bool,
      defaultEndCurrent: r['defaultEndCurrent'] as bool? ?? true);
}
