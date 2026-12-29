import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/review_store.dart';
import 'package:time_management_system/data/alarm_settings_store.dart';
import 'package:time_management_system/data/planning_store.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/data/template_store.dart';
import 'package:time_management_system/data/voice_preferences_store.dart';
import 'package:time_management_system/data/appearance_store.dart';
import 'package:time_management_system/domain/alarm_settings.dart';
import 'package:time_management_system/domain/calendar_time.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/review.dart';
import 'package:time_management_system/domain/templates.dart';

// Frozen v1 table shapes (independent of the current onCreate callback).
const _versionOne = [
  'CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, description TEXT NOT NULL, '
      'purpose TEXT NOT NULL, priority INTEGER NOT NULL, dueAt INTEGER, completed INTEGER NOT NULL, '
      'archived INTEGER NOT NULL, category TEXT NOT NULL, tags TEXT NOT NULL, steps TEXT NOT NULL, '
      'actionCompletion INTEGER NOT NULL)',
  'CREATE TABLE captures (id TEXT PRIMARY KEY, title TEXT NOT NULL, createdAt INTEGER NOT NULL, '
      'dismissed INTEGER NOT NULL, taskId TEXT REFERENCES tasks(id))',
  'CREATE TABLE blocks (id TEXT PRIMARY KEY, taskId TEXT NOT NULL REFERENCES tasks(id), '
      'start INTEGER NOT NULL, end INTEGER NOT NULL, latestStart INTEGER, latestEnd INTEGER)',
  'CREATE TABLE sessions (id TEXT PRIMARY KEY, taskId TEXT REFERENCES tasks(id), '
      'startedAt INTEGER NOT NULL, endedAt INTEGER, mode TEXT NOT NULL, plannedEnd INTEGER, '
      'resumeTaskId TEXT REFERENCES tasks(id))',
  'CREATE UNIQUE INDEX one_open_session ON sessions ((1)) WHERE endedAt IS NULL',
  'CREATE TABLE logs (id TEXT PRIMARY KEY, taskId TEXT REFERENCES tasks(id), title TEXT NOT NULL, '
      'start INTEGER NOT NULL, end INTEGER NOT NULL, notes TEXT NOT NULL, context TEXT NOT NULL, '
      'latestStart INTEGER, latestEnd INTEGER, fixedDurationSeconds INTEGER, '
      'sessionId TEXT REFERENCES sessions(id))',
  'CREATE TABLE checkins (id TEXT PRIMARY KEY, createdAt INTEGER NOT NULL, activity TEXT NOT NULL, '
      'next TEXT NOT NULL, notes TEXT NOT NULL, physicalEnergy INTEGER, mentalEnergy INTEGER, '
      'stress INTEGER, submitted INTEGER NOT NULL)',
  'CREATE TABLE reminders (id TEXT PRIMARY KEY, title TEXT NOT NULL, dueAt INTEGER NOT NULL, '
      'intervalMinutes INTEGER, enabled INTEGER NOT NULL)',
  'CREATE INDEX task_due ON tasks(archived, completed, dueAt)',
  'CREATE INDEX block_time ON blocks(start, end)',
  'CREATE INDEX block_task ON blocks(taskId)',
  'CREATE INDEX log_time ON logs(start, end)',
  'CREATE INDEX log_task ON logs(taskId)',
];

final day = DateTime(2026, 12, 19);
final start = DateTime(2026, 12, 19, 9);
final end = DateTime(2026, 12, 19, 10);
const task = PilotTask(
    id: 'task',
    title: 'Study',
    purpose: 'Prepare for test',
    category: 'School',
    tags: ['reading'],
    steps: [PilotStep(id: 's', title: 'Read')]);

Future<void> _historicalDatabase(String path, int version) async {
  final db = await openDatabase(path,
      version: version,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
      onCreate: (db, _) async {
        for (final sql in _versionOne) {
          await db.execute(sql);
        }
        if (version >= 2) await PlanningStore.createSchema(db);
        if (version >= 3) await TemplateStore.createSchema(db);
        if (version >= 4) {
          await ReviewStore.createSchema(db);
          await AlarmSettingsStore.createSchema(db);
        }
        if (version >= 5) await VoicePreferencesStore.createSchema(db);
        if (version >= 6) {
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
        if (version >= 7) await AppearanceStore.createSchema(db);
      });
  try {
    await db.insert('tasks', {
      'id': task.id,
      'title': task.title,
      'description': '',
      'purpose': task.purpose,
      'priority': 2,
      'dueAt': stamp(end),
      'completed': 0,
      'archived': 0,
      'category': 'School',
      'tags': '["reading"]',
      'steps':
          '[{"id":"s","title":"Read","required":1,"completed":0,"sourceId":null,"parentId":null}]',
      'actionCompletion': 0
    });
    await db.insert('blocks', {
      'id': 'old-block',
      'taskId': task.id,
      'start': stamp(start),
      'end': stamp(end),
      'latestStart': null,
      'latestEnd': null,
    });
    await db.insert(
        'sessions',
        PilotSession(
                id: 'old-session',
                taskId: task.id,
                startedAt: start,
                endedAt: end)
            .toRow());
    await db.insert(
        'logs',
        PilotLog(
                id: 'old-log',
                taskId: task.id,
                title: task.title,
                start: start,
                end: end,
                sessionId: 'old-session')
            .toRow());
    if (version >= 2) {
      final planning = PlanningStore.on(db);
      await planning.saveGoal(
          const Goal(id: 'old-goal', title: 'Learn', taskIds: ['task']));
      await planning.close();
    }
    if (version >= 3) {
      final templates = TemplateStore.on(db);
      await templates.saveRule(RepeatRule(
          id: 'old-rule',
          taskId: task.id,
          startDay: day,
          weekdays: {day.weekday},
          startMinute: 12 * 60,
          minutes: 30));
    }
  } finally {
    await db.close();
  }
}

void main() {
  late Directory directory;
  SQLitePilotStore? store;
  late String path;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tms_db_');
    path = p.join(directory.path, 'pilot.sqlite');
  });
  tearDown(() async {
    await store?.close();
    store = null;
    await directory.delete(recursive: true);
  });

  test('block policies persist across restart and reject unknown task links',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveTask(task);
    const rest = PilotTask(id: 'rest', title: 'Nap', category: 'Rest');
    await db.saveTask(rest);
    final block = PilotBlock(
        id: 'free',
        taskId: task.id,
        start: start,
        end: end,
        contextLabel: 'Free time',
        allowedTaskIds: [rest.id],
        allowedCategories: ['Rest'],
        unrestricted: true,
        zoneId: 'America/New_York');
    await db.saveBlock(block);
    await expectLater(
        db.saveBlock(PilotBlock(
            id: 'free',
            taskId: task.id,
            start: start,
            end: end,
            allowedTaskIds: ['missing'])),
        throwsArgumentError);
    await db.close();
    store = null;
    final reopened = store = await SQLitePilotStore.open(path: path);
    final saved = (await reopened.blocks()).single;
    expect(saved.contextLabel, 'Free time');
    expect(saved.allowedTaskIds, [rest.id]);
    expect(saved.allowedCategories, ['Rest']);
    expect(saved.unrestricted, isTrue);
    expect(saved.zoneId, 'America/New_York');
    expect(saved.permits(rest), isTrue);
  });

  test('DST gap reports issue without dropping other materialized dates',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveTask(task);
    final rule = RepeatRule(
        id: 'dst',
        taskId: task.id,
        startDay: DateTime(2026, 3, 1),
        weekdays: {DateTime.sunday},
        startMinute: 150,
        minutes: 30,
        zoneId: 'America/New_York');
    await db.templates.saveRule(rule);
    final issues = await db.templates
        .materializeRecurrences(DateTime(2026, 3, 1), DateTime(2026, 3, 15));
    expect(issues.single.issue, WallTimeIssue.gap);
    expect((await db.blocks()).map((b) => b.id).toSet(),
        {'recurrence:dst:2026-03-01', 'recurrence:dst:2026-03-15'});
    expect((await db.blocks()).every((b) => b.zoneId == 'America/New_York'),
        isTrue);
  });

  for (final version in [1, 2, 3, 4, 5, 6, 7]) {
    test('v$version migrates to v10 without losing linked history', () async {
      await _historicalDatabase(path, version);
      final migrated = store = await SQLitePilotStore.open(path: path);
      final old = (await migrated.tasks()).single;
      expect(old.steps.single.title, 'Read');
      expect(old.tags, ['reading']);
      final block = (await migrated.blocks()).single;
      expect(block.taskId, old.id);
      expect(block.contextLabel, 'Work');
      expect(block.allowedTaskIds, isEmpty);
      expect(block.allowedCategories, isEmpty);
      expect(block.unrestricted, isFalse);
      expect(block.zoneId, isNull);
      expect((await migrated.logs()).single.sessionId, 'old-session');
      expect((await migrated.logs()).single.definitionId, isNull);
      expect(await migrated.tracking.currentActivities(), isEmpty);
      expect(await migrated.tracking.sleepEvents(), isEmpty);
      expect((await migrated.appearance.load()).accent,
          AppearanceAccent.grayscale);
      expect((await migrated.sessions()).single.endedAt, end);
      if (version >= 2) {
        expect((await migrated.planning.goals()).single.taskIds, [old.id]);
      }
      if (version >= 3) {
        expect((await migrated.templates.rules()).single.id, 'old-rule');
      }
      await migrated.review
          .saveSample(StateSample(id: 'new-state', at: end, mental: 7));
      expect((await migrated.review.samples()).single.mental, 7);
      expect(await migrated.alarms.questions(), isNotEmpty);
      await migrated.close();
      store = null;
      final raw = await openDatabase(path);
      try {
        expect(await raw.getVersion(), 10);
        expect(await raw.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      } finally {
        await raw.close();
      }
    });
  }

  test('daily work survives restart and retries without duplicates', () async {
    final initial = store = await SQLitePilotStore.open(path: path);
    await initial.saveTask(task);
    await initial.saveCapture(
        PilotCapture(id: 'capture', title: 'Read again', createdAt: start));
    const converted = PilotTask(id: 'converted', title: 'Read again');
    await initial.convertCapture('capture', converted);
    await initial.convertCapture('capture', converted);
    await expectLater(
        initial.convertCapture(
            'capture', const PilotTask(id: 'another', title: 'Not duplicated')),
        throwsStateError);
    await initial.saveBlock(
        PilotBlock(id: 'block', taskId: task.id, start: start, end: end));
    await expectLater(
        initial.saveBlock(PilotBlock(
            id: 'orphan', taskId: 'missing', start: start, end: end)),
        throwsA(isA<DatabaseException>()));
    await initial.startSession(
        PilotSession(id: 'work', taskId: task.id, startedAt: start));
    final stopped = start.add(const Duration(minutes: 20));
    final breakSession = PilotSession(
        id: 'break',
        mode: 'break',
        startedAt: stopped,
        plannedEnd: stopped.add(const Duration(minutes: 15)));
    await initial.startSession(breakSession);
    await initial.startSession(breakSession);
    final log = PilotLog(
        id: 'log',
        taskId: task.id,
        title: task.title,
        start: start,
        end: stopped,
        sessionId: 'work');
    await initial.saveLog(log);
    await initial.saveLog(log);
    await initial.saveReminder(PilotReminder(
        id: 'reminder', title: 'Return', dueAt: breakSession.plannedEnd!));
    await initial.close();
    store = null;
    final reopened = store = await SQLitePilotStore.open(path: path);
    expect((await reopened.tasks()).length, 2);
    expect((await reopened.captures()).single.taskId, 'converted');
    expect((await reopened.blocks()).single.id, 'block');
    expect((await reopened.logs()).single.sessionId, 'work');
    final sessions = await reopened.sessions();
    expect(sessions.length, 2);
    expect(
        sessions.where((s) => s.endedAt == null).single.resumeTaskId, task.id);
    expect(sessions.singleWhere((s) => s.id == 'work').endedAt, stopped);
    expect((await reopened.reminders()).single.id, 'reminder');
  });

  test('recurrence materialization is idempotent and respects edits and skips',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveTask(task);
    final rule = RepeatRule(
        id: 'r',
        taskId: task.id,
        startDay: day,
        weekdays: {day.weekday},
        startMinute: 540,
        minutes: 30);
    await db.templates.saveRule(rule);
    final next = day.add(const Duration(days: 7));
    await db.templates.materializeRecurrences(day, next);
    await db.templates.materializeRecurrences(day, next);
    expect((await db.blocks()).length, 2);
    await db.saveBlock(PilotBlock(
        id: rule.occurrenceId(day),
        taskId: task.id,
        start: start,
        end: start.add(const Duration(minutes: 45))));
    await db.templates.skipOccurrence(rule.occurrenceId(next));
    await db.close();
    store = null;
    final reopened = store = await SQLitePilotStore.open(path: path);
    await reopened.templates.materializeRecurrences(day, next);
    expect((await reopened.blocks()).single.end,
        start.add(const Duration(minutes: 45)));
  });

  test('review snapshots retain context and corrections get fresh evidence',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveTask(task);
    await db.saveBlock(
        PilotBlock(id: 'block', taskId: task.id, start: start, end: end));
    await db.saveLog(PilotLog(
        id: 'log', taskId: task.id, title: task.title, start: start, end: end));
    final first = (await db.review.refreshAssessments(db, db.planning)).single;
    expect(first.segments.single.adherence, Adherence.aligned);
    await db.review.markReviewed(first,
        override: Adherence.deviation, reason: 'Manual correction');
    await db.saveBlock(PilotBlock(
        id: 'block',
        taskId: task.id,
        start: end,
        end: end.add(const Duration(hours: 1))));
    await db.close();
    store = null;
    final reopened = store = await SQLitePilotStore.open(path: path);
    final retained =
        (await reopened.review.refreshAssessments(reopened, reopened.planning))
            .single;
    expect(retained.segments.single.adherence, Adherence.aligned);
    expect(retained.override, Adherence.deviation);
    expect(retained.reason, 'Manual correction');
    await reopened.saveLog(PilotLog(
        id: 'log',
        taskId: task.id,
        title: task.title,
        start: start,
        end: end,
        notes: 'Corrected record'));
    final updated =
        (await reopened.review.refreshAssessments(reopened, reopened.planning))
            .single;
    expect(updated.fingerprint, isNot(first.fingerprint));
    expect(updated.reviewed, isFalse);
    expect(updated.segments.single.adherence, Adherence.unknown);
  });

  test('check-in draft survives restart and submission is exactly one record',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    final draft = ConfigurableCheckIn(
        id: 'draft',
        startedAt: start,
        answers: {'activity': 'Read chapter'},
        questions: defaultQuestions);
    await db.alarms.saveDraft(draft);
    await db.close();
    store = null;
    final reopened = store = await SQLitePilotStore.open(path: path);
    final restored = (await reopened.alarms.pending())!;
    expect(restored.answers, {'activity': 'Read chapter'});
    await reopened.alarms.submit(restored);
    await reopened.alarms.submit(restored);
    expect(await reopened.alarms.pending(), isNull);
    expect((await reopened.checkIns()).single.activity, 'Read chapter');
  });

  test('submitted check-in rejects invalid scales and stale draft writes',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    ConfigurableCheckIn answer(String rating) => ConfigurableCheckIn(
        id: 'ratings',
        startedAt: start,
        answers: {'physical': rating},
        questions: defaultQuestions);
    await db.alarms.saveDraft(answer('11'));
    await expectLater(db.alarms.submit(answer('11')), throwsArgumentError);
    expect(await db.checkIns(), isEmpty);
    expect((await db.alarms.pending())?.answers['physical'], '11');
    await db.alarms.submit(answer('7'));
    await db.alarms.submit(answer('2'));
    await expectLater(db.alarms.saveDraft(answer('2')), throwsStateError);
    await expectLater(db.alarms.discardDraft('ratings'), throwsStateError);
    expect((await db.checkIns()).single.physicalEnergy, 7);
    expect(await db.alarms.pending(), isNull);
  });

  test(
      'changing recurrence updates untouched future blocks, retaining edits and skips',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveTask(task);
    final first = localDay(DateTime.now().add(const Duration(days: 3)));
    final second = addLocalDays(first, 1), third = addLocalDays(first, 7);
    final fourth = addLocalDays(first, 8), fifth = addLocalDays(first, 14);
    RepeatRule rule(
            {required Set<int> weekdays,
            required int minute,
            bool enabled = true}) =>
        RepeatRule(
            id: 'future',
            taskId: task.id,
            startDay: first,
            weekdays: weekdays,
            startMinute: minute,
            minutes: 30,
            enabled: enabled);
    final original =
        rule(weekdays: {first.weekday, second.weekday}, minute: 540);
    await db.templates.saveRule(original);
    await db.templates.materializeRecurrences(first, fifth);
    final manualStart = DateTime(first.year, first.month, first.day, 13);
    await db.saveBlock(PilotBlock(
        id: original.occurrenceId(first),
        taskId: task.id,
        start: manualStart,
        end: manualStart.add(const Duration(minutes: 40))));
    await db.templates.skipOccurrence(original.occurrenceId(second));
    await db.templates.saveRule(rule(weekdays: {first.weekday}, minute: 720));
    final updated = {for (final b in await db.blocks()) b.id: b};
    expect(updated[original.occurrenceId(first)]!.start, manualStart);
    expect(updated.containsKey(original.occurrenceId(second)), isFalse);
    expect(updated[original.occurrenceId(third)]!.start.hour, 12);
    expect(updated.containsKey(original.occurrenceId(fourth)), isFalse);
    expect(updated[original.occurrenceId(fifth)]!.start.hour, 12);
    await db.templates
        .saveRule(rule(weekdays: {first.weekday, second.weekday}, minute: 600));
    await db.templates.materializeRecurrences(first, fifth);
    final restored = {for (final b in await db.blocks()) b.id: b};
    expect(restored[original.occurrenceId(first)]!.start, manualStart);
    expect(restored.containsKey(original.occurrenceId(second)), isFalse);
    expect(restored[original.occurrenceId(third)]!.start.hour, 10);
    expect(restored[original.occurrenceId(fourth)]!.start.hour, 10);
  });
}
