import 'dart:async';
import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/pilot_store.dart';
import '../domain/calendar_time.dart';
import '../domain/planning.dart';
import '../domain/day_plan.dart';

import 'planning_store.dart';
import 'template_store.dart';
import 'alarm_settings_store.dart';
import 'review_store.dart';
import 'voice_preferences_store.dart';
import 'backup_store.dart';
import 'appearance_store.dart';
import 'tracking_store.dart';
import 'organization_store.dart';

part 'daily_store.dart';

class SQLitePilotStore implements PilotStore, DayLogQuery, LogIdentityQuery {
  SQLitePilotStore._(this._db);
  final Database _db;
  late final planning = PlanningStore.on(_db, onRename: renameOccurrences);
  late final review = ReviewStore.on(_db);
  late final voicePreferences = VoicePreferencesStore.on(_db);
  late final appearance = AppearanceStore.on(_db);
  late final tracking = TrackingStore.on(_db,
      onChanged: () => _updates.add(null),
      onLogCommitted: (id) => _logUpdates.add(id));
  late final organization =
      OrganizationStore.on(_db, onChanged: () => _updates.add(null));
  late final backup = BackupStore.on(_db, onRestored: () {
    _updates.add(null);
    _logUpdates.add(null);
  });
  late final alarms =
      AlarmSettingsStore.on(_db, onChanged: () => _updates.add(null));
  late final templates =
      TemplateStore.on(_db, onChanged: () => _updates.add(null));
  final _updates = StreamController<void>.broadcast();
  final _logUpdates = StreamController<String?>.broadcast();
  @override
  Stream<void> get changes => _updates.stream;

  /// An ID identifies a freshly committed log revision. Null means a complete
  /// backup replaced the profile and existing review state must be refreshed.
  Stream<String?> get logChanges => _logUpdates.stream;

  static Future<SQLitePilotStore> open({String? path}) async {
    final db = await openDatabase(
      path ?? '${await getDatabasesPath()}/pilot.sqlite',
      version: 10,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, _) async {
        for (final statement in _schema) {
          await db.execute(statement);
        }
        await PlanningStore.createSchema(db);
        await TemplateStore.createSchema(db);
        await ReviewStore.createSchema(db);
        await AlarmSettingsStore.createSchema(db);
        await VoicePreferencesStore.createSchema(db);
        await AppearanceStore.createSchema(db);
        await TrackingStore.createSchema(db);
        await OrganizationStore.createSchema(db);
        await createDailySchema(db);
        await _addOccurrenceColumns(db);
      },
      onUpgrade: (db, oldVersion, _) async {
        if (oldVersion < 2) await PlanningStore.createSchema(db);
        if (oldVersion < 3) await TemplateStore.createSchema(db);
        if (oldVersion < 4) {
          await ReviewStore.createSchema(db);
          await AlarmSettingsStore.createSchema(db);
        }
        if (oldVersion < 5) await VoicePreferencesStore.createSchema(db);
        if (oldVersion < 6) {
          await db.execute(
              "ALTER TABLE blocks ADD COLUMN contextLabel TEXT NOT NULL DEFAULT 'Work'");
          await db.execute(
              "ALTER TABLE blocks ADD COLUMN allowedTaskIds TEXT NOT NULL DEFAULT '[]'");
          await db.execute(
              "ALTER TABLE blocks ADD COLUMN allowedCategories TEXT NOT NULL DEFAULT '[]'");
          await db.execute(
              'ALTER TABLE blocks ADD COLUMN unrestricted INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE blocks ADD COLUMN zoneId TEXT');
        }
        if (oldVersion < 7) await AppearanceStore.createSchema(db);
        if (oldVersion < 8) {
          await db.execute(
              'ALTER TABLE logs ADD COLUMN definitionId TEXT REFERENCES work_definitions(id) CHECK(taskId IS NULL OR definitionId IS NULL)');
          await TrackingStore.createSchema(db);
          await OrganizationStore.createSchema(db);
          await OrganizationStore.migrateLegacyTasks(db);
        }
        if (oldVersion < 9) await createDailySchema(db);
        if (oldVersion < 10) await _addOccurrenceColumns(db);
      },
    );
    return SQLitePilotStore._(db);
  }

  // Run after both the log and tracking schemas exist. Legacy entries retain
  // unknown title provenance and no recorded steps until explicitly edited.
  static Future<void> _addOccurrenceColumns(DatabaseExecutor db) async {
    for (final table in ['logs', 'current_activities']) {
      await db.execute('ALTER TABLE $table ADD COLUMN performedSteps TEXT');
      await db.execute('ALTER TABLE $table ADD COLUMN customTitle INTEGER '
          'CHECK (customTitle IN (0, 1))');
    }
  }

  Future<void> close() async {
    await planning.close();
    await review.close();
    await _db.close();
    await _updates.close();
    await _logUpdates.close();
  }

  static const _schema = [
    '''CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL,
      description TEXT NOT NULL, purpose TEXT NOT NULL, priority INTEGER NOT NULL,
      dueAt INTEGER, completed INTEGER NOT NULL, archived INTEGER NOT NULL,
      category TEXT NOT NULL, tags TEXT NOT NULL, steps TEXT NOT NULL,
      actionCompletion INTEGER NOT NULL)''',
    '''CREATE TABLE captures (id TEXT PRIMARY KEY, title TEXT NOT NULL,
      createdAt INTEGER NOT NULL, dismissed INTEGER NOT NULL,
      taskId TEXT REFERENCES tasks(id))''',
    '''CREATE TABLE blocks (id TEXT PRIMARY KEY, taskId TEXT NOT NULL REFERENCES tasks(id),
      start INTEGER NOT NULL, end INTEGER NOT NULL, latestStart INTEGER, latestEnd INTEGER,
      contextLabel TEXT NOT NULL DEFAULT 'Work', allowedTaskIds TEXT NOT NULL DEFAULT '[]',
      allowedCategories TEXT NOT NULL DEFAULT '[]', unrestricted INTEGER NOT NULL DEFAULT 0,
      zoneId TEXT)''',
    '''CREATE TABLE sessions (id TEXT PRIMARY KEY, taskId TEXT REFERENCES tasks(id),
      startedAt INTEGER NOT NULL, endedAt INTEGER, mode TEXT NOT NULL,
      plannedEnd INTEGER, resumeTaskId TEXT REFERENCES tasks(id))''',
    '''CREATE UNIQUE INDEX one_open_session ON sessions ((1)) WHERE endedAt IS NULL''',
    '''CREATE TABLE logs (id TEXT PRIMARY KEY, taskId TEXT REFERENCES tasks(id),
      title TEXT NOT NULL, start INTEGER NOT NULL, end INTEGER NOT NULL,
      notes TEXT NOT NULL, context TEXT NOT NULL, latestStart INTEGER, latestEnd INTEGER,
      fixedDurationSeconds INTEGER, sessionId TEXT REFERENCES sessions(id),
      definitionId TEXT REFERENCES work_definitions(id), CHECK(taskId IS NULL OR definitionId IS NULL))''',
    '''CREATE TABLE checkins (id TEXT PRIMARY KEY, createdAt INTEGER NOT NULL,
      activity TEXT NOT NULL, next TEXT NOT NULL, notes TEXT NOT NULL,
      physicalEnergy INTEGER, mentalEnergy INTEGER, stress INTEGER, submitted INTEGER NOT NULL)''',
    '''CREATE TABLE reminders (id TEXT PRIMARY KEY, title TEXT NOT NULL,
      dueAt INTEGER NOT NULL, intervalMinutes INTEGER, enabled INTEGER NOT NULL)''',
    'CREATE INDEX task_due ON tasks(archived, completed, dueAt)',
    'CREATE INDEX block_time ON blocks(start, end)',
    'CREATE INDEX block_task ON blocks(taskId)',
    'CREATE INDEX log_time ON logs(start, end)',
    'CREATE INDEX log_task ON logs(taskId)',
  ];

  Future<void> _write(Future<void> Function(Transaction) operation) async {
    await _db.transaction(operation);
    _updates.add(null);
  }

  Future<void> _upsert(DatabaseExecutor db, String table, Row row) async {
    final updated =
        await db.update(table, row, where: 'id = ?', whereArgs: [row['id']]);
    if (updated == 0) await db.insert(table, row);
  }

  Future<List<T>> _list<T>(
      String table, String order, T Function(Row) read) async {
    return (await _db.query(table, orderBy: order)).map(read).toList();
  }

  void _title(String title) {
    if (title.trim().isEmpty) throw ArgumentError('Enter a title.');
  }

  Row _taskRow(PilotTask task) {
    _title(task.title);
    final ids = task.steps.map((step) => step.id).toSet();
    if (ids.length != task.steps.length) {
      throw ArgumentError('Duplicate step IDs.');
    }
    for (final step in task.steps) {
      _title(step.title);
      final seen = {step.id};
      var parent = step.parentId;
      while (parent != null) {
        if (!ids.contains(parent) || !seen.add(parent)) {
          throw ArgumentError('Invalid step hierarchy.');
        }
        parent = task.steps.firstWhere((item) => item.id == parent).parentId;
      }
    }
    if (task.actionCompletion && requiredLeafSteps(task.steps).isEmpty) {
      throw ArgumentError('Action-based completion needs a required step.');
    }
    return {
      'id': task.id,
      'title': task.title,
      'description': task.description,
      'purpose': task.purpose,
      'priority': task.priority,
      'dueAt': maybeStamp(task.dueAt),
      'completed': bit(task.effectiveCompleted),
      'archived': bit(task.archived),
      'category': task.category,
      'tags': jsonEncode(task.tags),
      'steps': jsonEncode(task.steps.map((step) => step.toRow()).toList()),
      'actionCompletion': bit(task.actionCompletion),
    };
  }

  PilotTask _task(Row row) => PilotTask(
        id: row['id'] as String,
        title: row['title'] as String,
        description: row['description'] as String,
        purpose: row['purpose'] as String,
        priority: row['priority'] as int,
        dueAt: maybeTime(row['dueAt']),
        completed: flag(row['completed']),
        archived: flag(row['archived']),
        category: row['category'] as String,
        tags: (jsonDecode(row['tags'] as String) as List).cast<String>(),
        steps: (jsonDecode(row['steps'] as String) as List)
            .map((step) =>
                PilotStep.fromRow((step as Map).cast<String, Object?>()))
            .toList(),
        actionCompletion: flag(row['actionCompletion']),
      );

  @override
  Future<List<PilotTask>> tasks() =>
      _list('tasks', 'title COLLATE NOCASE, id', _task);
  @override
  Future<List<PilotCapture>> captures() =>
      _list('captures', 'createdAt DESC', PilotCapture.fromRow);
  @override
  Future<List<PilotBlock>> blocks() async => (await scheduleSnapshot()).blocks;

  /// Calendar, Today and Review need the same revision of each block and
  /// its guidance. Keep old calendar entries as their native editable rows.
  Future<({List<PilotBlock> blocks, List<DayPlan> plans})> scheduleSnapshot() =>
      _db.transaction((db) async {
        final blocks = (await db.query('blocks', orderBy: 'start, end'))
            .map(PilotBlock.fromRow)
            .toList();
        final plans = await readDayPlans(db, scheduledOnly: true);
        for (final plan in plans) {
          blocks.addAll(plan.schedule());
        }
        blocks.sort((a, b) => a.start.compareTo(b.start));
        return (blocks: blocks, plans: plans);
      }, exclusive: false);

  @override
  Future<List<PilotLog>> logs() =>
      _list('logs', 'start DESC', PilotLog.fromRow);

  @override
  Future<List<PilotLog>> logsForPeriod(DateTime from, DateTime to) async {
    if (!from.isBefore(to)) {
      throw ArgumentError('Period end must follow start.');
    }
    final records = await _db.query('logs',
        where: 'start < ? AND COALESCE(latestEnd, end) > ?',
        whereArgs: [stamp(to), stamp(from)],
        orderBy: 'start DESC');
    return records.map(PilotLog.fromRow).toList();
  }

  @override
  Future<List<PilotLog>> logsByIds(Set<String> ids) async {
    if (ids.isEmpty) return [];
    final keys = ids.toList();
    final logs = <PilotLog>[];
    // Bound SQL parameters for SQLite versions with the 999-variable limit.
    for (var i = 0; i < keys.length; i += 500) {
      final chunk = keys.skip(i).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final records = await _db.query('logs',
          where: 'id IN ($placeholders)', whereArgs: chunk);
      logs.addAll(records.map(PilotLog.fromRow));
    }
    logs.sort((a, b) => b.start.compareTo(a.start));
    return logs;
  }

  @override
  Future<List<PilotSession>> sessions() =>
      _list('sessions', 'startedAt DESC', PilotSession.fromRow);
  @override
  Future<List<PilotCheckIn>> checkIns() =>
      _list('checkins', 'createdAt DESC', PilotCheckIn.fromRow);
  @override
  Future<List<PilotCheckIn>> checkInsForPeriod(
      DateTime from, DateTime to) async {
    if (!from.isBefore(to)) {
      throw ArgumentError('Period end must follow start.');
    }
    final records = await _db.query('checkins',
        where: 'createdAt >= ? AND createdAt < ?',
        whereArgs: [stamp(from), stamp(to)],
        orderBy: 'createdAt DESC');
    return records.map(PilotCheckIn.fromRow).toList();
  }

  @override
  Future<List<PilotReminder>> reminders() =>
      _list('reminders', 'dueAt', PilotReminder.fromRow);

  @override
  Future<void> saveTask(PilotTask item) => _write((db) async {
        await renameOccurrences(db, 'taskId', item.id, item.title);

        await _upsert(db, 'tasks', _taskRow(item));
        if (item.category.trim().isNotEmpty || item.tags.isNotEmpty) {
          await OrganizationStore.migrateLegacyTasks(db, taskId: item.id);
        }
      });
  @override
  Future<void> saveCapture(PilotCapture item) {
    _title(item.title);
    return _write((db) => _upsert(db, 'captures', item.toRow()));
  }

  @override
  Future<void> convertCapture(String captureId, PilotTask task) =>
      _write((db) async {
        final rows =
            await db.query('captures', where: 'id = ?', whereArgs: [captureId]);
        if (rows.isEmpty) throw StateError('Capture not found.');
        final capture = PilotCapture.fromRow(rows.single);
        if (capture.taskId != null) {
          if (capture.taskId == task.id) return;
          throw StateError('Capture has already been converted.');
        }
        await _upsert(db, 'tasks', _taskRow(task));
        if (task.category.trim().isNotEmpty || task.tags.isNotEmpty) {
          await OrganizationStore.migrateLegacyTasks(db, taskId: task.id);
        }
        await db.update('captures', {'taskId': task.id},
            where: 'id = ?', whereArgs: [captureId]);
      });
  @override
  Future<void> saveBlock(PilotBlock item) {
    validateInterval(item.start, item.end,
        latestStart: item.latestStart, latestEnd: item.latestEnd);
    if (item.zoneId != null) dateInZone(item.zoneId!, item.start);
    if (item.contextLabel.trim().isEmpty ||
        item.allowedCategories.any((category) => category.trim().isEmpty) ||
        item.allowedTaskIds.any((id) => id.trim().isEmpty)) {
      throw ArgumentError('Enter a block context and valid allowed items.');
    }
    return _write((db) async {
      for (final taskId in item.allowedTaskIds.toSet()) {
        if ((await db.query('tasks',
                columns: ['id'], where: 'id=?', whereArgs: [taskId]))
            .isEmpty) {
          throw ArgumentError('Unknown allowed task.');
        }
      }
      await _upsert(db, 'blocks', item.toRow());
    });
  }

  @override
  Future<void> saveLog(PilotLog item) async {
    _title(item.title);
    validateInterval(item.start, item.end,
        latestStart: item.latestStart,
        latestEnd: item.latestEnd,
        fixedSeconds: item.fixedDurationSeconds);
    await _write((db) async {
      if (item.taskId != null && item.definitionId != null) {
        throw ArgumentError(
            'Choose a task or a reusable definition, not both.');
      }
      if ((await db.query('current_activities',
              columns: ['id'], where: 'id=?', whereArgs: [item.id]))
          .isNotEmpty) {
        throw StateError(
            'End the current activity before editing its finalized log.');
      }
      // Fingerprint rows omit unknown fields. An UPDATE needs explicit nulls
      // when the user removes a link or occurrence-specific information.
      final row = item.toRow()
        ..['definitionId'] = item.definitionId
        ..putIfAbsent('performedSteps', () => null)
        ..putIfAbsent('customTitle', () => null);
      await _upsert(db, 'logs', row);
    });
    _logUpdates.add(item.id);
  }

  void _validateSession(PilotSession item) {
    if (item.mode != 'active' && item.mode != 'break') {
      throw ArgumentError('Unknown session mode.');
    }
    if (item.endedAt?.isBefore(item.startedAt) == true ||
        item.plannedEnd?.isAfter(item.startedAt) == false) {
      throw ArgumentError('Invalid session times.');
    }
  }

  @override
  Future<void> saveSession(PilotSession item) {
    _validateSession(item);
    return _write((db) => _upsert(db, 'sessions', item.toRow()));
  }

  @override
  Future<void> startSession(PilotSession item,
      {Set<String> endIds = const {}}) {
    _validateSession(item);
    if (item.endedAt != null) {
      throw ArgumentError('A new session must be open.');
    }
    return _write((db) async {
      final existing =
          await db.query('sessions', where: 'id = ?', whereArgs: [item.id]);
      if (existing.isNotEmpty) return;
      for (final id in endIds) {
        await tracking.finishForTransition(db, id, item.startedAt);
      }
      final active = await db.query('sessions', where: 'endedAt IS NULL');
      if (active.isNotEmpty) {
        final previous = PilotSession.fromRow(active.single);
        if (item.startedAt.isBefore(previous.startedAt)) {
          throw ArgumentError('Transition cannot precede the session start.');
        }
        await db.update('sessions', {'endedAt': stamp(item.startedAt)},
            where: 'id = ?', whereArgs: [previous.id]);
        if (item.mode == 'break' && item.resumeTaskId == null) {
          final row = item.toRow();
          row['resumeTaskId'] = previous.mode == 'break'
              ? previous.resumeTaskId
              : previous.taskId;
          await db.insert('sessions', row);
          return;
        }
      }
      await db.insert('sessions', item.toRow());
    }).then((_) {
      for (final id in endIds) {
        _logUpdates.add(id);
      }
    });
  }

  @override
  Future<void> stopSession(DateTime at) => _write((db) async {
        final active = await db.query('sessions', where: 'endedAt IS NULL');
        if (active.isEmpty) return;
        final item = PilotSession.fromRow(active.single);
        if (at.isBefore(item.startedAt)) {
          throw ArgumentError('Stop cannot precede start.');
        }
        await db.update('sessions', {'endedAt': stamp(at)},
            where: 'id = ?', whereArgs: [item.id]);
      });
  @override
  Future<void> saveCheckIn(PilotCheckIn item) {
    for (final value in [item.physicalEnergy, item.mentalEnergy, item.stress]) {
      if (value != null && (value < 0 || value > 10)) {
        throw ArgumentError('Ratings must be between 0 and 10.');
      }
    }
    return _write((db) => _upsert(db, 'checkins', item.toRow()));
  }

  @override
  Future<void> saveReminder(PilotReminder item) {
    _title(item.title);
    if (item.intervalMinutes != null && item.intervalMinutes! <= 0) {
      throw ArgumentError('Reminder interval must be positive.');
    }
    return _write((db) => _upsert(db, 'reminders', item.toRow()));
  }
}
