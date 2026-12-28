import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/pilot_store.dart';
import '../domain/tracking.dart';
import '../domain/planning.dart';

class TrackingStore {
  TrackingStore.on(this._db, {this.onChanged, this.onLogCommitted});
  final Database _db;
  final void Function()? onChanged;
  final void Function(String)? onLogCommitted;

  static const tableNames = [
    'current_activities',
    'sleep_events',
    'tracking_preferences'
  ];
  static Future<void> createSchema(DatabaseExecutor db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS current_activities (
      id TEXT PRIMARY KEY, title TEXT NOT NULL, startedAt INTEGER NOT NULL,
      taskId TEXT REFERENCES tasks(id), definitionId TEXT REFERENCES work_definitions(id),
      context TEXT NOT NULL, notes TEXT NOT NULL, CHECK(taskId IS NULL OR definitionId IS NULL))''');
    await db.execute('''CREATE TABLE IF NOT EXISTS sleep_events (
      sequence INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE,
      kind TEXT NOT NULL, at INTEGER NOT NULL, notes TEXT NOT NULL)''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS sleep_events_at ON sleep_events(at,sequence)');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS tracking_preferences (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)');
  }

  static void validateActivity(CurrentActivity activity) {
    if (activity.id.trim().isEmpty ||
        activity.title.trim().isEmpty ||
        activity.context.trim().isEmpty) {
      throw ArgumentError('Enter an activity title, identity and context.');
    }
    if (activity.taskId != null && activity.definitionId != null) {
      throw ArgumentError('Choose a task or a reusable definition, not both.');
    }
  }

  static void validatePreferences(TrackingPreferences preferences) {
    if (preferences.intervalMinutes < 1 || preferences.intervalMinutes > 1440) {
      throw ArgumentError(
          'Reporting interval must be between 1 and 1440 minutes.');
    }
  }

  static Future<void> validateReference(
      DatabaseExecutor db, String? taskId, String? definitionId) async {
    if (taskId != null && definitionId != null) {
      throw ArgumentError('Choose a task or a reusable definition, not both.');
    }
    if (taskId != null &&
        (await db.query('tasks',
                columns: ['id'], where: 'id=?', whereArgs: [taskId]))
            .isEmpty) {
      throw ArgumentError('The selected task does not exist.');
    }
    if (definitionId != null &&
        (await db.query('work_definitions',
                columns: ['id'], where: 'id=?', whereArgs: [definitionId]))
            .isEmpty) {
      throw ArgumentError('The selected definition does not exist.');
    }
  }

  Future<List<CurrentActivity>> currentActivities() => _current(_db);
  Future<List<CurrentActivity>> _current(DatabaseExecutor db) async =>
      (await db.query('current_activities', orderBy: 'startedAt,id'))
          .map(CurrentActivity.fromRow)
          .toList();
  Future<List<SleepEvent>> sleepEvents() => _sleepEvents(_db);
  Future<List<SleepEvent>> _sleepEvents(DatabaseExecutor db) async =>
      (await db.query('sleep_events', orderBy: 'at,sequence'))
          .map(SleepEvent.fromRow)
          .toList();

  void _publish(List<PilotLog> logs) {
    onChanged?.call();
    for (final log in logs) {
      onLogCommitted?.call(log.id);
    }
  }

  bool _sameRow(Row a, Row b) =>
      a.entries.every((entry) => b[entry.key] == entry.value);
  Future<PilotLog?> finishForTransition(
      DatabaseExecutor db, String id, DateTime at) async {
    final rows =
        await db.query('current_activities', where: 'id=?', whereArgs: [id]);
    if (rows.isEmpty) {
      final existing = await db.query('logs', where: 'id=?', whereArgs: [id]);
      if (existing.isNotEmpty && existing.single['end'] == stamp(at)) {
        return null;
      }
      throw StateError('The selected activity is no longer running.');
    }
    final activity = CurrentActivity.fromRow(rows.single);
    if (!at.isAfter(activity.startedAt)) {
      throw ArgumentError('An activity must end after it starts.');
    }
    final log = PilotLog(
        id: activity.id,
        title: activity.title,
        taskId: activity.taskId,
        definitionId: activity.definitionId,
        start: activity.startedAt,
        end: at,
        context: activity.context,
        performedSteps: activity.performedSteps,
        customTitle: activity.customTitle,
        notes: activity.notes);
    await db.insert('logs', log.toRow());
    await db.delete('current_activities', where: 'id=?', whereArgs: [id]);
    return log;
  }

  Future<List<PilotLog>> startActivities(List<CurrentActivity> activities,
      {Set<String> endIds = const {},
      WorkDefinition? capture,
      Future<void> Function(DatabaseExecutor)? saveProgress}) async {
    if (activities.isEmpty) {
      throw ArgumentError('Choose at least one activity to start.');
    }
    if (activities.map((a) => a.id).toSet().length != activities.length) {
      throw ArgumentError('Activity IDs must be distinct.');
    }
    final at = activities.first.startedAt;
    for (final activity in activities) {
      validateActivity(activity);
      if (!activity.startedAt.isAtSameMomentAs(at) ||
          endIds.contains(activity.id)) {
        throw ArgumentError(
            'New activities must share one start and must not also be ended.');
      }
    }
    final ended = <PilotLog>[];
    await _db.transaction((db) async {
      if (capture != null) {
        if (capture.kind != WorkKind.undefined ||
            activities.single.definitionId != capture.id ||
            capture.title.trim().isEmpty) {
          throw ArgumentError('Invalid new object.');
        }
        await db.insert('work_definitions', {
          'id': capture.id,
          'title': capture.title,
          'payload': jsonEncode(capture.toRow())
        });
      }
      await saveProgress?.call(db);
      for (final id in endIds) {
        final log = await finishForTransition(db, id, at);
        if (log != null) ended.add(log);
      }
      for (final activity in activities) {
        await validateReference(db, activity.taskId, activity.definitionId);
        final existing = await db.query('current_activities',
            where: 'id=?', whereArgs: [activity.id]);
        if (existing.isNotEmpty) {
          if (_sameRow(activity.toRow(), existing.single)) continue;
          throw StateError(
              'An activity with this identity is already running.');
        }
        if ((await db.query('logs',
                columns: ['id'], where: 'id=?', whereArgs: [activity.id]))
            .isNotEmpty) {
          throw StateError('This activity was already finalized.');
        }
        await db.insert('current_activities', activity.toRow());
      }
    });
    _publish(ended);
    return ended;
  }

  Future<List<PilotLog>> endActivities(Set<String> ids, DateTime at) async {
    if (ids.isEmpty) return [];
    final logs = <PilotLog>[];
    await _db.transaction((db) async {
      for (final id in ids) {
        final log = await finishForTransition(db, id, at);
        if (log != null) logs.add(log);
      }
    });
    _publish(logs);
    return logs;
  }

  /// Explicit correction/linking of a running provisional activity.
  Future<void> saveCurrentActivity(CurrentActivity activity) async {
    validateActivity(activity);
    await _db.transaction((db) async {
      await validateReference(db, activity.taskId, activity.definitionId);
      final rows = await db
          .query('current_activities', where: 'id=?', whereArgs: [activity.id]);
      if (rows.isEmpty) throw StateError('The activity is no longer running.');
      final old = CurrentActivity.fromRow(rows.single);
      if (!old.startedAt.isAtSameMomentAs(activity.startedAt)) {
        throw ArgumentError(
            'Linking an activity cannot change its recorded start.');
      }
      await db.update('current_activities', activity.toRow(),
          where: 'id=?', whereArgs: [activity.id]);
    });
    onChanged?.call();
  }

  Future<DateTime?> lastLogEnd(DateTime now) async {
    final result = await _db.rawQuery(
        'SELECT MAX(COALESCE(latestEnd,end)) AS at FROM logs WHERE COALESCE(latestEnd,end)<=?',
        [stamp(now)]);
    return maybeTime(result.single['at']);
  }

  Future<void> correctCurrent(CurrentActivity original, CurrentActivity edited,
      {DateTime? end}) async {
    validateActivity(edited);
    if (original.id != edited.id ||
        original.context != edited.context ||
        edited.startedAt.isAfter(DateTime.now()) ||
        (end != null && end.isAfter(DateTime.now()))) {
      throw ArgumentError('Check the activity identity and time.');
    }
    final logs = <PilotLog>[];
    await _db.transaction((db) async {
      final current = await db
          .query('current_activities', where: 'id=?', whereArgs: [original.id]);
      if (current.isEmpty || !_sameRow(original.toRow(), current.single)) {
        throw StateError('This activity changed. Reopen it to edit.');
      }
      await validateReference(db, edited.taskId, edited.definitionId);
      await db.update('current_activities', edited.toRow(),
          where: 'id=?', whereArgs: [original.id]);
      if (end != null) {
        final log = await finishForTransition(db, original.id, end);
        if (log != null) logs.add(log);
      }
    });
    _publish(logs);
  }

  Future<DateTime?> latestBoundary(DateTime beforeOrAt) async {
    final at = stamp(beforeOrAt);
    final rows = await _db.rawQuery('''SELECT MAX(boundary) AS latest FROM (
      SELECT COALESCE(latestEnd,end) AS boundary FROM logs WHERE COALESCE(latestEnd,end) <= ?
      UNION ALL SELECT createdAt FROM checkins WHERE submitted=1 AND createdAt <= ?
      UNION ALL SELECT at FROM sleep_events WHERE kind='wake' AND at <= ?
      )''', [at, at, at]);
    return maybeTime(rows.single['latest']);
  }

  Future<void> recordSleepEvent(SleepEvent event) async {
    final ended = <PilotLog>[];
    await _db.transaction((db) async {
      final events = await _sleepEvents(db);
      final existing = events.where((old) => old.id == event.id).firstOrNull;
      if (existing != null) {
        if (_sameRow(event.toRow(), existing.toRow())) return;
        throw StateError('A sleep event with this identity already exists.');
      }
      deriveSleepSessions([...events, event]);
      if (event.kind == SleepEventKind.bedtime) {
        for (final activity in await _current(db)) {
          final log = await finishForTransition(db, activity.id, event.at);
          if (log != null) ended.add(log);
        }
        final legacy = await db.query('sessions', where: 'endedAt IS NULL');
        if (legacy.isNotEmpty) {
          final session = PilotSession.fromRow(legacy.single);
          if (event.at.isBefore(session.startedAt)) {
            throw ArgumentError(
                'Bedtime cannot precede the current work or break session.');
          }
          await db.update('sessions', {'endedAt': stamp(event.at)},
              where: 'id=?', whereArgs: [session.id]);
        }
      }
      await db.insert('sleep_events', event.toRow());
    });
    _publish(ended);
  }

  Future<void> cancelBedtime({DateTime? at}) => recordSleepEvent(SleepEvent(
      id: newId(),
      kind: SleepEventKind.cancelBedtime,
      at: at ?? DateTime.now()));
  Future<List<SleepSession>> sleepSessions() async =>
      deriveSleepSessions(await sleepEvents());
  Future<List<WakingDay>> wakingDays({DateTime? through}) async =>
      deriveWakingDays(await sleepEvents(), through: through);

  Future<TrackingPreferences> preferences() async {
    final rows = await _db.query('tracking_preferences', where: 'id=1');
    return rows.isEmpty
        ? const TrackingPreferences()
        : TrackingPreferences.fromRow(
            (jsonDecode(rows.single['payload'] as String) as Map)
                .cast<String, Object?>());
  }

  Future<void> savePreferences(TrackingPreferences value) async {
    validatePreferences(value);
    await _db.insert(
        'tracking_preferences', {'id': 1, 'payload': jsonEncode(value.toRow())},
        conflictAlgorithm: ConflictAlgorithm.replace);
    onChanged?.call();
  }
}
