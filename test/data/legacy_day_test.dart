import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/alarm_settings_store.dart';
import 'package:time_management_system/data/appearance_store.dart';
import 'package:time_management_system/data/backup_store.dart';
import 'package:time_management_system/data/organization_store.dart';
import 'package:time_management_system/data/planning_store.dart';
import 'package:time_management_system/data/review_store.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/data/template_store.dart';
import 'package:time_management_system/data/tracking_store.dart';
import 'package:time_management_system/data/voice_preferences_store.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/templates.dart';
import 'package:time_management_system/domain/tracking.dart';

// Original base DDL from df33836. Exercise the production upgrade callback
// with a real v8 user_version and no day_plans or work_rules.
const _v8Schema = [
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
];

final day = DateTime(2026, 4, 1);
final next = addLocalDays(day, 1);
final legacyBlock = PilotBlock(
    id: 'legacy',
    taskId: 'read',
    start: DateTime(2026, 4, 1, 9),
    end: DateTime(2026, 4, 1, 10),
    latestStart: DateTime(2026, 4, 1, 9, 15),
    latestEnd: DateTime(2026, 4, 1, 10, 15),
    contextLabel: 'Custom study',
    allowedCategories: ['Morning'],
    allowedTaskIds: ['walk'],
    zoneId: 'America/New_York');
const routine = RoutineTemplate(
    id: 'legacy-template',
    title: 'Start the day',
    anchorMinute: 420,
    capacityMinutes: 75,
    slots: [
      TemplateSlot(id: 'walk', taskId: 'walk', minutes: 15, relativeMinutes: 5),
      TemplateSlot(
          id: 'read',
          category: 'Reading',
          minutes: 25,
          required: false,
          fixedMinute: 480)
    ]);
final rule = RepeatRule(
    id: 'legacy-rule',
    taskId: 'walk',
    startDay: day,
    endDay: next,
    weekdays: {day.weekday, next.weekday},
    startMinute: 720,
    minutes: 30);

Future<String> createV8(String path) async {
  final db = await openDatabase(path,
      version: 8,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
      onCreate: (db, _) async {
        for (final sql in _v8Schema) {
          await db.execute(sql);
        }
        await PlanningStore.createSchema(db);
        await TemplateStore.createSchema(db);
        await ReviewStore.createSchema(db);
        await AlarmSettingsStore.createSchema(db);
        await VoicePreferencesStore.createSchema(db);
        await AppearanceStore.createSchema(db);
        await TrackingStore.createSchema(db);
        await OrganizationStore.createSchema(db);
      });
  try {
    for (final id in ['read', 'walk']) {
      await db.insert('tasks', {
        'id': id,
        'title': id,
        'description': '',
        'purpose': '',
        'priority': 1,
        'dueAt': null,
        'completed': 0,
        'archived': 0,
        'category': id == 'read' ? 'Reading' : '',
        'tags': '[]',
        'steps': '[]',
        'actionCompletion': 0
      });
    }
    await db.insert('blocks', legacyBlock.toRow());
    final templates = TemplateStore.on(db);
    await templates.saveTemplate(routine);
    await templates.saveRule(rule);
    await templates.materializeRecurrences(day, next);
    await templates.skipOccurrence(rule.occurrenceId(next));
    final old = await BackupStore.on(db).exportJson();
    expect(jsonDecode(old)['schemaVersion'], 8);
    expect(jsonDecode(old)['tables'], isNot(contains('day_plans')));
    return old;
  } finally {
    await db.close();
  }
}

Future<void> expectLegacy(SQLitePilotStore db) async {
  expect((await db.templates.templates()).single.toRow(), routine.toRow());
  expect((await db.templates.rules()).single.toRow(), rule.toRow());
  await db.templates.materializeRecurrences(day, next);
  final blocks = await db.blocks();
  expect(blocks.map((b) => b.id), ['legacy', rule.occurrenceId(day)]);
  expect(blocks.first.toRow(), legacyBlock.toRow());
  final preview = previewTemplate((await db.templates.templates()).single, next,
      await db.tasks(), {'read': 'read', 'walk': 'walk'});
  expect(preview.blocks.map((b) => b.start),
      [DateTime(2026, 4, 2, 7, 5), DateTime(2026, 4, 2, 8)]);
}

DayPlan plan() => DayPlan('day:2026-04-01', 'Wednesday', day, [
      DayBlock(id: 'first', name: 'Morning', minute: 420, groups: [
        PlanGroup(items: [
          PlanItem('object:read'),
          PlanItem('category:*', required: false)
        ])
      ]),
      DayBlock(
          id: 'second', name: 'Lunch', minute: 600, after: 'first', offset: 10)
    ]);

void main() {
  late Directory directory;
  late String path;
  SQLitePilotStore? store;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tms_daily_v8_');
    path = p.join(directory.path, 'migration.sqlite');
  });
  tearDown(() async {
    await store?.close();
    store = null;
    await directory.delete(recursive: true);
  });

  test(
      'v8 upgrade and replacement restore keep calendar, rules, skipped instances and routines independent',
      () async {
    final v8 = await createV8(path);
    final db = store = await SQLitePilotStore.open(path: path);
    final summary = await db.backup.inspect(await db.backup.exportJson());
    expect(summary.schemaVersion, 10);
    expect(summary.tables['day_plans'], 0);
    expect(summary.tables['work_rules'], 0);
    await expectLegacy(db);
    await db.saveDay(plan());
    await db.saveShared('walk', 'Edited', 'task', WorkRule.include);
    expect((await db.blocks()), hasLength(4));
    await db.backup.restoreJson(v8);
    await expectLegacy(db);
    expect(await db.dayPlans(), isEmpty);
    expect((await db.workIndex()).rules, isEmpty);
    final source = plan();
    final saved = DayPlan('routine', 'Test routine', null, source.copyBlocks());
    final copy =
        DayPlan('day:2026-04-02', 'Thursday', next, saved.copyBlocks());
    copy.blocks.first.minutes = 20;
    copy.blocks.first.items.first.status = 'done';
    for (final data in [source, saved, copy]) {
      await db.saveDay(data);
    }
    final current = await db.backup.exportJson();
    await db.close();
    store = null;
    final restored = store = await SQLitePilotStore.open(
        path: p.join(directory.path, 'restored.sqlite'));
    await restored.backup.restoreJson(current);
    final plans = {for (final v in await restored.dayPlans()) v.id: v};
    expect(plans[copy.id]!.schedule().last.start, DateTime(2026, 4, 2, 7, 30));
    expect(
        plans[source.id]!.schedule().last.start, DateTime(2026, 4, 1, 8, 10));
    expect(plans[saved.id]!.blocks.first.items.first.pending, isTrue);
    expect(plans[copy.id]!.blocks.first.items.first.status, 'done');
    expect(
        (await restored.blocks()).where((b) => b.id == 'legacy').single.toRow(),
        legacyBlock.toRow());
    expect((await restored.blocks()), hasLength(6));
    expect(
        (await restored.templates.templates()).single.toRow(), routine.toRow());
    await restored.backup.restoreJson(v8);
    await expectLegacy(restored);
  });

  test(
      'v9 upgrade and restore preserve current and past activities, plans and Work settings',
      () async {
    await createV8(path);
    final v9 = await openDatabase(path,
        version: 9, onUpgrade: (db, _, __) => createDailySchema(db));
    final old = await () async {
      try {
        await v9.insert('logs', {
          'id': 'finished',
          'title': 'Morning reading',
          'taskId': 'read',
          'start': stamp(day),
          'end': stamp(day.add(const Duration(hours: 1))),
          'notes': 'first note',
          'context': 'active'
        });
        await v9.insert('current_activities', {
          'id': 'running',
          'title': 'Walk',
          'taskId': 'walk',
          'startedAt': stamp(next),
          'context': 'active',
          'notes': 'second note'
        });
        await v9.insert('day_plans',
            {'id': plan().id, 'payload': jsonEncode(plan().toRow())});
        await v9.insert(
            'work_rules', {'id': 'read', 'rule': WorkRule.include.name});
        return await BackupStore.on(v9).exportJson();
      } finally {
        await v9.close();
      }
    }();
    expect(jsonDecode(old)['schemaVersion'], 9);
    final db = store = await SQLitePilotStore.open(path: path);
    Future<void> checkLegacyFields() async {
      final data = jsonDecode(await db.backup.exportJson());
      expect(data['schemaVersion'], 10);
      expect(data['tables']['logs'].single['title'], 'Morning reading');
      expect(
          data['tables']['current_activities'].single['notes'], 'second note');
      for (final table in ['logs', 'current_activities']) {
        final row = data['tables'][table].single;
        expect(row, containsPair('performedSteps', null));
        expect(row, containsPair('customTitle', null));
      }
      expect((await db.dayPlans()).single.toRow(), plan().toRow());
      expect((await db.workIndex()).rules['read'], WorkRule.include);
    }

    await checkLegacyFields();
    final snapshot = jsonDecode(await db.backup.exportJson());
    final steps = jsonEncode(['Drive', 'Wait for food', 'Drive']);
    for (final table in ['logs', 'current_activities']) {
      final row = snapshot['tables'][table].single;
      row['performedSteps'] = steps;
      row['customTitle'] = table == 'logs' ? 1 : 0;
    }
    await db.backup.restoreJson(jsonEncode(snapshot));
    expect(
        jsonDecode(await db.backup.exportJson())['tables'], snapshot['tables']);
    final log = (await db.logs()).single;
    await db.saveLog(PilotLog(
        id: log.id,
        title: log.title,
        taskId: log.taskId,
        start: log.start,
        end: log.end,
        notes: log.notes));
    final cleared = jsonDecode(await db.backup.exportJson())['tables'];
    expect(cleared['logs'].single['performedSteps'], isNull);
    expect(cleared['logs'].single['customTitle'], isNull);
    expect(cleared['current_activities'].single['performedSteps'], steps);
    expect(cleared['current_activities'].single['customTitle'], 0);
    await db.backup.restoreJson(old);
    await checkLegacyFields();

    // Remove columns and tables that had not shipped in each older export.
    // The v8 fixture above also exercises an actual pre-v9 SQL database.
    for (final version in [5, 6, 7, 8]) {
      final backup = jsonDecode(old) as Map;
      backup['schemaVersion'] = version;
      final tables = backup['tables'] as Map;
      tables.remove('day_plans');
      tables.remove('work_rules');
      if (version < 8) {
        tables['logs'].single.remove('definitionId');
        tables.removeWhere((key, value) =>
            TrackingStore.tableNames.contains(key) ||
            key.startsWith('organization_'));
      }
      if (version < 7) tables.remove('appearance_preferences');
      if (version < 6) {
        for (final row in tables['blocks']) {
          for (final key in [
            'contextLabel',
            'allowedTaskIds',
            'allowedCategories',
            'unrestricted',
            'zoneId'
          ]) {
            row.remove(key);
          }
        }
      }
      await db.backup.restoreJson(jsonEncode(backup));
      final restored = jsonDecode(await db.backup.exportJson())['tables'];
      expect(restored['logs'].single, containsPair('customTitle', null));
      expect(restored['logs'].single, containsPair('performedSteps', null));
      expect(restored['logs'].single['notes'], 'first note');
      expect(restored['current_activities'],
          version == 8 ? hasLength(1) : isEmpty);
      expect(restored['day_plans'], isEmpty);
      expect(restored['work_rules'], isEmpty);
      expect((await db.templates.templates()).single.toRow(), routine.toRow());
    }
  });

  test(
      'v10 rejects malformed schedules and identities without replacing local records',
      () async {
    final db = store = await SQLitePilotStore.open(path: path);
    await db.saveShared('read', 'Read', 'undefined', WorkRule.include);
    await db.saveLog(PilotLog(
        id: 'past',
        title: 'Read',
        definitionId: 'read',
        start: day,
        end: next));
    await db.tracking.startActivities([
      CurrentActivity(
          id: 'running', title: 'Read', definitionId: 'read', startedAt: next)
    ]);
    await db.saveDay(plan());
    await db.templates.saveTemplate(routine);
    final snapshot = await db.backup.exportJson();
    await db
        .saveTask(const PilotTask(id: 'keep', title: 'Created after backup'));
    final before = (jsonDecode(await db.backup.exportJson()) as Map)['tables'];
    Future<void> reject(void Function(Map tables) change) async {
      final backup = jsonDecode(snapshot) as Map;
      change(backup['tables']);
      final bad = jsonEncode(backup);
      await expectLater(db.backup.inspect(bad), throwsFormatException);
      await expectLater(db.backup.restoreJson(bad), throwsFormatException);
      expect(jsonDecode(await db.backup.exportJson())['tables'], before);
    }

    for (final table in ['logs', 'current_activities']) {
      for (final steps in ['{', 'null', '{}', '[1]', '[""]', '["   "]']) {
        await reject(
            (tables) => tables[table].single['performedSteps'] = steps);
      }
      await reject((tables) => tables[table].single['customTitle'] = 2);
      await reject((tables) => tables[table].single.remove('performedSteps'));
    }
    await reject((tables) => tables['work_rules'].single['rule'] = 'invalid');
    await reject(
        (tables) => tables['work_rules'].add(tables['work_rules'].single));
    await reject(
        (tables) => tables['day_plans'].add(tables['day_plans'].single));
    await reject((tables) => tables['work_rules'].single['id'] = 'missing');
    await reject((tables) => tables['day_plans'].single['id'] = 'wrong');
    await reject((tables) => tables['work_definitions'].single['id'] = 'wrong');
    await reject(
        (tables) => tables['routine_templates'].single['id'] = 'wrong');
    await reject((tables) {
      final row = tables['routine_templates'].single;
      final data = jsonDecode(row['payload']) as Map;
      data['slots'][0]['minutes'] = 0;
      row['payload'] = jsonEncode(data);
    });
    await reject((tables) {
      final row = tables['day_plans'].single;
      final data = jsonDecode(row['payload']) as Map;
      data['id'] = 'second-plan';
      tables['day_plans'].add({'id': data['id'], 'payload': jsonEncode(data)});
    });
    for (final change in <void Function(Map)>[
      (r) => r['date'] = '2026-02-30T00:00:00.000',
      (r) => r.remove('date'),
      (r) => r['blocks'][0]['after'] = 'second',
      (r) => r['blocks'][1]['id'] = 'first',
      (r) => r['blocks'][0]['groups'][0]['items'][0]['ref'] = 'object:missing',
      (r) => r['blocks'][0]['groups'][0]['items'][0]['status'] = 'invalid',
    ]) {
      await reject((tables) {
        final row = tables['day_plans'].single;
        final data = jsonDecode(row['payload']) as Map;
        change(data);
        row['payload'] = jsonEncode(data);
      });
    }
    // A constraint failure late in the import must roll back prior deletes.
    final bad = jsonDecode(snapshot) as Map;
    bad['tables']['tasks'].add({...before['tasks'].single, 'id': 'collision'});
    bad['tables']['tasks'].add(bad['tables']['tasks'].single);
    await expectLater(db.backup.restoreJson(jsonEncode(bad)),
        throwsA(isA<DatabaseException>()));
    expect(jsonDecode(await db.backup.exportJson())['tables'], before);
  });
}
