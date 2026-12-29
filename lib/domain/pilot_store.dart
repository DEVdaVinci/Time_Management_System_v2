import 'dart:convert';
import 'dart:math';

final _random = Random.secure();

String newId() {
  final bytes = List.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex =
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

typedef Row = Map<String, Object?>;

int stamp(DateTime value) => value.millisecondsSinceEpoch;
DateTime time(Object? value) =>
    DateTime.fromMillisecondsSinceEpoch(value as int);
DateTime? maybeTime(Object? value) => value == null ? null : time(value);
int? maybeStamp(DateTime? value) => value?.millisecondsSinceEpoch;
bool flag(Object? value) => value == 1;
int bit(bool value) => value ? 1 : 0;

class PilotStep {
  const PilotStep(
      {required this.id,
      required this.title,
      this.required = true,
      this.completed = false,
      this.sourceId,
      this.parentId});
  final String id, title;
  final bool required, completed;
  final String? sourceId, parentId;
  Row toRow() => {
        'id': id,
        'title': title,
        'required': bit(required),
        'completed': bit(completed),
        'sourceId': sourceId,
        'parentId': parentId
      };
  factory PilotStep.fromRow(Row r) => PilotStep(
      id: r['id'] as String,
      title: r['title'] as String,
      required: flag(r['required']),
      completed: flag(r['completed']),
      sourceId: r['sourceId'] as String?,
      parentId: r['parentId'] as String?);
}

Iterable<PilotStep> requiredLeafSteps(List<PilotStep> steps) =>
    steps.where((step) {
      if (!step.required || steps.any((child) => child.parentId == step.id)) {
        return false;
      }
      var parent = step.parentId;
      while (parent != null) {
        final ancestor = steps.firstWhere((item) => item.id == parent);
        if (!ancestor.required) return false;
        parent = ancestor.parentId;
      }
      return true;
    });

class PilotTask {
  const PilotTask(
      {required this.id,
      required this.title,
      this.description = '',
      this.purpose = '',
      this.priority = 0,
      this.dueAt,
      this.completed = false,
      this.archived = false,
      this.category = '',
      this.tags = const [],
      this.steps = const [],
      this.actionCompletion = false});
  final String id, title, description, purpose, category;
  final int priority;
  final DateTime? dueAt;
  final bool completed, archived, actionCompletion;
  final List<String> tags;
  final List<PilotStep> steps;

  bool get effectiveCompleted {
    if (!actionCompletion) return completed;
    final requiredLeaves = requiredLeafSteps(steps).toList();
    return requiredLeaves.isNotEmpty &&
        requiredLeaves.every((step) => step.completed);
  }
}

class PilotCapture {
  const PilotCapture(
      {required this.id,
      required this.title,
      required this.createdAt,
      this.dismissed = false,
      this.taskId});
  final String id, title;
  final DateTime createdAt;
  final bool dismissed;
  final String? taskId;
  Row toRow() => {
        'id': id,
        'title': title,
        'createdAt': stamp(createdAt),
        'dismissed': bit(dismissed),
        'taskId': taskId
      };
  factory PilotCapture.fromRow(Row r) => PilotCapture(
      id: r['id'] as String,
      title: r['title'] as String,
      createdAt: time(r['createdAt']),
      dismissed: flag(r['dismissed']),
      taskId: r['taskId'] as String?);
}

class PilotBlock {
  const PilotBlock(
      {required this.id,
      required this.taskId,
      required this.start,
      required this.end,
      this.latestStart,
      this.latestEnd,
      this.contextLabel = 'Work',
      this.allowedTaskIds = const [],
      this.allowedCategories = const [],
      this.unrestricted = false,
      this.zoneId});
  final String id, taskId;
  final DateTime start, end;
  final DateTime? latestStart, latestEnd;
  final String contextLabel;
  final List<String> allowedTaskIds, allowedCategories;
  final bool unrestricted;

  /// Original wall-clock zone, when known. Start/end remain absolute instants.
  final String? zoneId;

  bool permits(PilotTask? task) =>
      unrestricted ||
      (task != null &&
          (taskId == task.id ||
              allowedTaskIds.contains(task.id) ||
              allowedCategories.contains(task.category)));

  bool get hasExplicitAllowance =>
      unrestricted || allowedTaskIds.isNotEmpty || allowedCategories.isNotEmpty;

  Row toRow() => {
        'id': id,
        'taskId': taskId,
        'start': stamp(start),
        'end': stamp(end),
        'latestStart': maybeStamp(latestStart),
        'latestEnd': maybeStamp(latestEnd),
        'contextLabel': contextLabel,
        'allowedTaskIds': jsonEncode(allowedTaskIds),
        'allowedCategories': jsonEncode(allowedCategories),
        'unrestricted': bit(unrestricted),
        'zoneId': zoneId,
      };
  factory PilotBlock.fromRow(Row r) => PilotBlock(
      id: r['id'] as String,
      taskId: r['taskId'] as String,
      start: time(r['start']),
      end: time(r['end']),
      latestStart: maybeTime(r['latestStart']),
      latestEnd: maybeTime(r['latestEnd']),
      contextLabel: r['contextLabel'] as String? ?? 'Work',
      allowedTaskIds:
          (jsonDecode(r['allowedTaskIds'] as String? ?? '[]') as List)
              .cast<String>(),
      allowedCategories:
          (jsonDecode(r['allowedCategories'] as String? ?? '[]') as List)
              .cast<String>(),
      unrestricted: flag(r['unrestricted']),
      zoneId: r['zoneId'] as String?);
}

// Recorded step titles belong to a single occurrence. Never resolve them
// through the current task or activity definition when reading history.
List<String> readPerformedSteps(Row row) {
  final encoded = row['performedSteps'];
  if (encoded == null) return const [];
  final steps = jsonDecode(encoded as String);
  if (steps is! List ||
      steps.any((step) => step is! String || step.trim().isEmpty)) {
    throw const FormatException('Invalid performed steps.');
  }
  return List<String>.unmodifiable(steps);
}

bool? readCustomTitle(Row row) => switch (row['customTitle']) {
      null => null,
      0 => false,
      1 => true,
      _ => throw const FormatException('Invalid log title flag.')
    };

class PilotLog {
  const PilotLog(
      {required this.id,
      this.taskId,
      this.definitionId,
      required this.title,
      required this.start,
      required this.end,
      this.notes = '',
      this.context = 'active',
      this.latestStart,
      this.latestEnd,
      this.fixedDurationSeconds,
      this.performedSteps = const [],
      this.customTitle,
      this.sessionId});
  final List<String> performedSteps;
  final bool? customTitle;
  final String id, title, notes, context;
  final String? taskId, definitionId, sessionId;
  final DateTime start, end;
  final DateTime? latestStart, latestEnd;
  final int? fixedDurationSeconds;
  Row toRow() => {
        'id': id,
        'taskId': taskId,
        // Preserve old assessment fingerprints when there is no definition.
        if (definitionId != null) 'definitionId': definitionId,
        'title': title,
        'start': stamp(start),
        'end': stamp(end),
        'notes': notes,
        'context': context,
        'latestStart': maybeStamp(latestStart),
        'latestEnd': maybeStamp(latestEnd),
        'fixedDurationSeconds': fixedDurationSeconds,
        'sessionId': sessionId,
        // Omit absent fields to retain pre-upgrade review fingerprints.
        if (performedSteps.isNotEmpty)
          'performedSteps': jsonEncode(performedSteps),
        if (customTitle != null) 'customTitle': customTitle! ? 1 : 0,
      };
  factory PilotLog.fromRow(Row r) => PilotLog(
      id: r['id'] as String,
      taskId: r['taskId'] as String?,
      definitionId: r['definitionId'] as String?,
      title: r['title'] as String,
      start: time(r['start']),
      end: time(r['end']),
      notes: r['notes'] as String,
      context: r['context'] as String,
      latestStart: maybeTime(r['latestStart']),
      latestEnd: maybeTime(r['latestEnd']),
      fixedDurationSeconds: r['fixedDurationSeconds'] as int?,
      performedSteps: readPerformedSteps(r),
      customTitle: readCustomTitle(r),
      sessionId: r['sessionId'] as String?);
}

class PilotSession {
  const PilotSession(
      {required this.id,
      this.taskId,
      required this.startedAt,
      this.endedAt,
      this.mode = 'active',
      this.plannedEnd,
      this.resumeTaskId});
  final String id, mode;
  final String? taskId, resumeTaskId;
  final DateTime startedAt;
  final DateTime? endedAt, plannedEnd;
  Row toRow() => {
        'id': id,
        'taskId': taskId,
        'startedAt': stamp(startedAt),
        'endedAt': maybeStamp(endedAt),
        'mode': mode,
        'plannedEnd': maybeStamp(plannedEnd),
        'resumeTaskId': resumeTaskId
      };
  factory PilotSession.fromRow(Row r) => PilotSession(
      id: r['id'] as String,
      taskId: r['taskId'] as String?,
      startedAt: time(r['startedAt']),
      endedAt: maybeTime(r['endedAt']),
      mode: r['mode'] as String,
      plannedEnd: maybeTime(r['plannedEnd']),
      resumeTaskId: r['resumeTaskId'] as String?);
}

class PilotCheckIn {
  const PilotCheckIn(
      {required this.id,
      required this.createdAt,
      this.activity = '',
      this.next = '',
      this.notes = '',
      this.physicalEnergy,
      this.mentalEnergy,
      this.stress,
      this.submitted = true});
  final String id, activity, next, notes;
  final DateTime createdAt;
  final int? physicalEnergy, mentalEnergy, stress;
  final bool submitted;
  Row toRow() => {
        'id': id,
        'createdAt': stamp(createdAt),
        'activity': activity,
        'next': next,
        'notes': notes,
        'physicalEnergy': physicalEnergy,
        'mentalEnergy': mentalEnergy,
        'stress': stress,
        'submitted': bit(submitted)
      };
  factory PilotCheckIn.fromRow(Row r) => PilotCheckIn(
      id: r['id'] as String,
      createdAt: time(r['createdAt']),
      activity: r['activity'] as String,
      next: r['next'] as String,
      notes: r['notes'] as String,
      physicalEnergy: r['physicalEnergy'] as int?,
      mentalEnergy: r['mentalEnergy'] as int?,
      stress: r['stress'] as int?,
      submitted: flag(r['submitted']));
}

class PilotReminder {
  const PilotReminder(
      {required this.id,
      required this.title,
      required this.dueAt,
      this.intervalMinutes,
      this.enabled = true});
  final String id, title;
  final DateTime dueAt;
  final int? intervalMinutes;
  final bool enabled;
  Row toRow() => {
        'id': id,
        'title': title,
        'dueAt': stamp(dueAt),
        'intervalMinutes': intervalMinutes,
        'enabled': bit(enabled)
      };
  factory PilotReminder.fromRow(Row r) => PilotReminder(
      id: r['id'] as String,
      title: r['title'] as String,
      dueAt: time(r['dueAt']),
      intervalMinutes: r['intervalMinutes'] as int?,
      enabled: flag(r['enabled']));
}

void validateInterval(DateTime start, DateTime end,
    {DateTime? latestStart, DateTime? latestEnd, int? fixedSeconds}) {
  final maxStart = latestStart ?? start;
  final maxEnd = latestEnd ?? end;
  if (maxStart.isBefore(start) ||
      maxEnd.isBefore(end) ||
      !maxEnd.isAfter(start)) {
    throw ArgumentError('Invalid time bounds.');
  }
  if (fixedSeconds != null) {
    final duration = Duration(seconds: fixedSeconds);
    if (fixedSeconds <= 0 ||
        end.difference(start) != duration ||
        maxEnd.difference(maxStart) != duration) {
      throw ArgumentError('Duration disagrees with the time bounds.');
    }
  }
}

Duration elapsedCoverage(Iterable<PilotLog> logs) {
  final exact = logs
      .where((log) =>
          (log.latestStart == null || log.latestStart == log.start) &&
          (log.latestEnd == null || log.latestEnd == log.end))
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  DateTime? end;
  var total = Duration.zero;
  for (final log in exact) {
    final start = end == null || log.start.isAfter(end) ? log.start : end;
    if (log.end.isAfter(start)) total += log.end.difference(start);
    if (end == null || log.end.isAfter(end)) end = log.end;
  }
  return total;
}

abstract class PilotStore {
  Stream<void> get changes;
  Future<List<PilotTask>> tasks();
  Future<List<PilotCapture>> captures();
  Future<List<PilotBlock>> blocks();
  Future<List<PilotLog>> logs();
  Future<List<PilotSession>> sessions();
  Future<List<PilotCheckIn>> checkIns();
  Future<List<PilotReminder>> reminders();
  Future<void> saveTask(PilotTask item);
  Future<void> saveCapture(PilotCapture item);
  Future<void> saveBlock(PilotBlock item);
  Future<void> saveLog(PilotLog item);
  Future<void> saveSession(PilotSession item);
  Future<void> startSession(PilotSession item);
  Future<void> stopSession(DateTime at);
  Future<void> saveCheckIn(PilotCheckIn item);
  Future<void> saveReminder(PilotReminder item);
  Future<void> convertCapture(String captureId, PilotTask task);
}

/// Optional bounded history reads, leaving the full-store API available for
/// exports, reconciliation and stores without an indexed implementation.
abstract interface class DayLogQuery {
  Future<List<PilotLog>> logsForPeriod(DateTime from, DateTime to);
  Future<List<PilotCheckIn>> checkInsForPeriod(DateTime from, DateTime to);
}

/// Optional direct identifier lookup for evaluating only committed DAL changes.
abstract interface class LogIdentityQuery {
  Future<List<PilotLog>> logsByIds(Set<String> ids);
}
