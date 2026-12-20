import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/tracking.dart';

void main() {
  late Directory directory;
  late String path;
  SQLitePilotStore? store;
  final day = DateTime(2026, 12, 20);
  DateTime at(int hour, [int minute = 0]) =>
      DateTime(day.year, day.month, day.day, hour, minute);
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tms_tracking_');
    path = p.join(directory.path, 'pilot.sqlite');
    store = await SQLitePilotStore.open(path: path);
  });
  tearDown(() async {
    await store?.close();
    store = null;
    await directory.delete(recursive: true);
  });

  test('concurrent tracking, selected replacement, linking and idempotent ends',
      () async {
    final db = store!;
    await db.saveTask(const PilotTask(id: 'task', title: 'Study'));
    await db.planning.saveDefinition(const WorkDefinition(
        id: 'definition', title: 'Podcast', kind: WorkKind.action));
    final commits = <String?>[];
    final subscription = db.logChanges.listen(commits.add);
    try {
      final reading = CurrentActivity(
          id: 'a', title: 'Read', startedAt: at(9), taskId: 'task');
      final listening = CurrentActivity(
          id: 'b',
          title: 'Podcast',
          startedAt: at(9),
          definitionId: 'definition');
      await db.tracking.startActivities([reading, listening]);
      expect((await db.tracking.currentActivities()).length, 2);
      await db.tracking.startActivities(
          [CurrentActivity(id: 'c', title: 'Notes', startedAt: at(9, 30))],
          endIds: {'a'});
      expect((await db.tracking.currentActivities()).map((a) => a.id).toSet(),
          {'b', 'c'});
      await db.tracking.saveCurrentActivity(CurrentActivity(
          id: 'c', title: 'Notes', startedAt: at(9, 30), taskId: 'task'));
      await db.tracking.endActivities({'b', 'c'}, at(10));
      await db.tracking
          .endActivities({'b', 'c'}, at(10)); // Retry does not duplicate.
      final logs = {for (final log in await db.logs()) log.id: log};
      expect(logs.keys.toSet(), {'a', 'b', 'c'});
      expect(logs['b']!.definitionId, 'definition');
      expect(logs['c']!.taskId, 'task');
      expect(elapsedCoverage(logs.values), const Duration(hours: 1));
      expect(await db.tracking.currentActivities(), isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(commits.toSet(), {'a', 'b', 'c'});
      expect(commits.length, 3);
      await db.saveLog(
          PilotLog(id: 'b', title: 'Unlinked', start: at(9), end: at(10)));
      expect((await db.logsByIds({'b'})).single.definitionId, isNull);
      await expectLater(
          db.saveLog(PilotLog(
              id: 'bad',
              title: 'Bad links',
              taskId: 'task',
              definitionId: 'definition',
              start: at(9),
              end: at(10))),
          throwsArgumentError);
    } finally {
      await subscription.cancel();
    }
  });

  test(
      'bedtime ends tracking and legacy session atomically; cancellation retains logs and day',
      () async {
    final db = store!;
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'wake-initial', kind: SleepEventKind.wake, at: at(8)));
    await db.tracking.startActivities(
        [CurrentActivity(id: 'a', title: 'Read', startedAt: at(21))]);
    await db.startSession(
        PilotSession(id: 'legacy', mode: 'break', startedAt: at(21)));
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'bed-cancel', kind: SleepEventKind.bedtime, at: at(22)));
    expect(await db.tracking.currentActivities(), isEmpty);
    expect((await db.logs()).single.end, at(22));
    expect((await db.sessions()).single.endedAt, at(22));
    expect(
        (await db.tracking.wakingDays(through: at(22, 1))).single.end, at(22));
    await db.tracking.cancelBedtime(at: at(22, 5));
    expect(
        (await db.tracking.wakingDays(through: at(22, 6))).single.end, isNull);
    expect((await db.logs()).length, 1);
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'bed', kind: SleepEventKind.bedtime, at: at(23)));
    final interruption = at(25), resume = at(25, 30), wake = at(31);
    await db.tracking.recordSleepEvent(SleepEvent(
        id: 'interrupt', kind: SleepEventKind.interruption, at: interruption));
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'resume', kind: SleepEventKind.resume, at: resume));
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'wake', kind: SleepEventKind.wake, at: wake));
    final sessions = await db.tracking.sleepSessions();
    expect(sessions.first.canceled, isTrue);
    expect(sessions.last.sleepDuration, const Duration(hours: 7, minutes: 30));
    final days = await db.tracking
        .wakingDays(through: wake.add(const Duration(hours: 1)));
    expect(days.map((d) => d.end), [at(23), null]);
    expect(await db.tracking.latestBoundary(wake), wake);
  });

  test('failed bedtime keeps currents and timeline intact', () async {
    final db = store!;
    await db.tracking.startActivities(
        [CurrentActivity(id: 'a', title: 'Read', startedAt: at(22))]);
    await expectLater(
        db.tracking.recordSleepEvent(SleepEvent(
            id: 'invalid', kind: SleepEventKind.bedtime, at: at(21))),
        throwsArgumentError);
    expect((await db.tracking.currentActivities()).single.id, 'a');
    expect(await db.tracking.sleepEvents(), isEmpty);
    expect(await db.logs(), isEmpty);
  });

  test('latest boundary excludes drafts and future observations', () async {
    final db = store!;
    await db
        .saveLog(PilotLog(id: 'a', title: 'Read', start: at(8), end: at(9)));
    await db.saveCheckIn(
        PilotCheckIn(id: 'draft', createdAt: at(10), submitted: false));
    await db.saveCheckIn(PilotCheckIn(id: 'done', createdAt: at(9, 30)));
    await db.saveCheckIn(PilotCheckIn(id: 'future', createdAt: at(12)));
    await db.tracking.startActivities(
        [CurrentActivity(id: 'ongoing', title: 'Read', startedAt: at(10))]);
    expect(await db.tracking.latestBoundary(at(11)), at(9, 30));
  });

  test(
      'v8 backup restores live tracking, preferences and older v7 backup defaults',
      () async {
    final db = store!;
    await db.saveTask(const PilotTask(
        id: 'task', title: 'Study', category: 'School', tags: ['Read']));
    await db.saveLog(PilotLog(
        id: 'old', taskId: 'task', title: 'Study', start: at(8), end: at(9)));
    await db.tracking.recordSleepEvent(
        SleepEvent(id: 'wake', kind: SleepEventKind.wake, at: at(7)));
    await db.tracking.startActivities([
      CurrentActivity(
          id: 'current', title: 'Read', startedAt: at(9), taskId: 'task')
    ]);
    await db.tracking.savePreferences(const TrackingPreferences(
        dayMode: TrackingDayMode.waking, intervalMinutes: 30));
    final current = await db.backup.exportJson();
    await db.tracking.endActivities({'current'}, at(10));
    await db.backup.restoreJson(current);
    expect((await db.tracking.currentActivities()).single.id, 'current');
    expect((await db.tracking.sleepEvents()).single.id, 'wake');
    expect((await db.tracking.preferences()).intervalMinutes, 30);
    final older = jsonDecode(current) as Map;
    older['schemaVersion'] = 7;
    final tables = older['tables'] as Map;
    for (final name in [
      'current_activities',
      'sleep_events',
      'tracking_preferences',
      'organization_categories',
      'organization_category_parents',
      'organization_tags',
      'organization_tag_parents',
      'organization_assignments',
      'organization_object_tags'
    ]) {
      tables.remove(name);
    }
    for (final row in tables['logs'] as List) {
      (row as Map).remove('definitionId');
    }
    await db.backup.restoreJson(jsonEncode(older));
    expect((await db.logs()).single.id, 'old');
    expect((await db.logs()).single.definitionId, isNull);
    expect(await db.tracking.currentActivities(), isEmpty);
    expect(await db.tracking.sleepEvents(), isEmpty);
    expect((await db.tracking.preferences()).compact, isTrue);
    expect((await db.tracking.preferences()).reminderEnabled, isTrue);
    final migrated = jsonDecode(await db.backup.exportJson()) as Map;
    final migratedTables = migrated['tables'] as Map;
    expect((migratedTables['organization_categories'] as List).single['title'],
        'School');
  });
}
