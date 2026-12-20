import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/review.dart';

void main() {
  late Directory directory;
  late SQLitePilotStore store;
  final from = DateTime(2026, 12, 19), to = DateTime(2026, 12, 20);
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('tms_day_query_');
    store = await SQLitePilotStore.open(
        path: p.join(directory.path, 'pilot.sqlite'));
  });
  tearDown(() async {
    await store.close();
    await directory.delete(recursive: true);
  });

  test(
      'bounded queries include overlap and uncertain latest end, exclude boundary touches',
      () async {
    for (final log in [
      PilotLog(
          id: 'before',
          title: 'Before',
          start: from.subtract(const Duration(hours: 2)),
          end: from),
      PilotLog(
          id: 'overlap',
          title: 'Overlap',
          start: from.subtract(const Duration(hours: 1)),
          end: from.add(const Duration(hours: 1))),
      PilotLog(
          id: 'uncertain',
          title: 'Uncertain',
          start: from.subtract(const Duration(hours: 3)),
          end: from.subtract(const Duration(hours: 1)),
          latestEnd: from.add(const Duration(minutes: 30))),
      PilotLog(
          id: 'today',
          title: 'Today',
          start: from,
          end: from.add(const Duration(hours: 2))),
      PilotLog(
          id: 'next',
          title: 'Next',
          start: to,
          end: to.add(const Duration(hours: 1))),
    ]) {
      await store.saveLog(log);
    }
    for (final checkIn in [
      PilotCheckIn(
          id: 'before',
          createdAt: from.subtract(const Duration(milliseconds: 1))),
      PilotCheckIn(id: 'first', createdAt: from),
      PilotCheckIn(
          id: 'last', createdAt: to.subtract(const Duration(milliseconds: 1))),
      PilotCheckIn(id: 'after', createdAt: to),
    ]) {
      await store.saveCheckIn(checkIn);
    }
    expect((await store.logsForPeriod(from, to)).map((l) => l.id).toSet(),
        {'overlap', 'uncertain', 'today'});
    expect((await store.checkInsForPeriod(from, to)).map((c) => c.id).toSet(),
        {'first', 'last'});
    expect((await store.logs()).length, 5);
    expect((await store.checkIns()).length, 4);
    expect(
        (await store.logsByIds({'today', 'next', 'unknown'})).map((l) => l.id),
        ['next', 'today']);
    expect(await store.logsByIds({}), isEmpty);
    await expectLater(store.logsForPeriod(to, from), throwsArgumentError);
  });

  test('only committed log writes and restore emit log identity events',
      () async {
    final events = <String?>[];
    final subscription = store.logChanges.listen(events.add);
    try {
      await store.saveTask(const PilotTask(id: 't', title: 'Task'));
      expect(events, isEmpty);
      final log = PilotLog(
          id: 'l',
          taskId: 't',
          title: 'Work',
          start: from,
          end: from.add(const Duration(hours: 1)));
      await store.saveLog(log);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['l']);
      await expectLater(
          store.saveLog(PilotLog(
              id: 'bad',
              taskId: 'missing',
              title: 'Failed',
              start: from,
              end: from.add(const Duration(hours: 1)))),
          throwsA(isA<DatabaseException>()));
      await Future<void>.delayed(Duration.zero);
      expect(events, ['l']);
      final backup = await store.backup.exportJson();
      await store.backup.restoreJson(backup);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['l', null]);
    } finally {
      await subscription.cancel();
    }
  });

  test('targeted review assesses only requested current log identities',
      () async {
    await store.saveTask(const PilotTask(id: 't', title: 'Task'));
    final firstEnd = from.add(const Duration(hours: 1));
    final secondEnd = from.add(const Duration(hours: 2));
    await store.saveLog(PilotLog(
        id: 'first', taskId: 't', title: 'First', start: from, end: firstEnd));
    await store.saveLog(PilotLog(
        id: 'second',
        taskId: 't',
        title: 'Second',
        start: firstEnd,
        end: secondEnd));
    final first = (await store.review
            .refreshAssessments(store, store.planning, logIds: {'first'}))
        .single;
    expect(first.logId, 'first');
    expect(first.segments.single.adherence, Adherence.unknown);
    await store.saveBlock(
        PilotBlock(id: 'planned', taskId: 't', start: from, end: secondEnd));
    // The first log retains its historical assessment; the second has not been
    // assessed until requested and therefore sees the currently saved plan.
    final second = (await store.review
            .refreshAssessments(store, store.planning, logIds: {'second'}))
        .single;
    expect(second.segments.single.adherence, Adherence.aligned);
    final full = {
      for (final a
          in await store.review.refreshAssessments(store, store.planning))
        a.logId: a
    };
    expect(full['first']!.segments.single.adherence, Adherence.unknown);
    expect(full['second']!.segments.single.adherence, Adherence.aligned);
    expect(
        await store.review.pending(store, store.planning, logIds: {}), isEmpty);
  });
}
