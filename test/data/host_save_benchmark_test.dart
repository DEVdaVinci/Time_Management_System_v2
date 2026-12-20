import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/calendar_time.dart';
import 'package:time_management_system/domain/pilot_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  initializeCalendarTime();

  test('host SQLite save latency with a substantial local history', () async {
    final directory = await Directory.systemTemp.createTemp('tms_q04_');
    final path = '${directory.path}/pilot.sqlite';
    final store = await SQLitePilotStore.open(path: path);
    try {
      final db = await openDatabase(path);
      final start = DateTime(2026, 1, 1, 8);

      // Seed the actual application schema with a single batched transaction.
      // Fixture setup is excluded from the timing trials.
      await db.transaction((tx) async {
        final batch = tx.batch();
        for (var i = 0; i < 1000; i++) {
          batch.insert('tasks', {
            'id': 'fixture-task-$i',
            'title': 'Fixture task $i',
            'description': 'Synthetic task for benchmark',
            'purpose': 'Measure local save latency',
            'priority': i % 4,
            'dueAt': stamp(start.add(Duration(days: i ~/ 10))),
            'completed': 0,
            'archived': 0,
            'category': 'Benchmark',
            'tags': '["fixture"]',
            'steps': '[{"id":"fixture-step-$i","title":"Read",'
                '"required":1,"completed":0,"sourceId":null,"parentId":null}]',
            'actionCompletion': 1,
          });
        }
        for (var i = 0; i < 10000; i++) {
          final at = start.add(Duration(minutes: i * 15));
          batch.insert(
              'logs',
              PilotLog(
                id: 'fixture-log-$i',
                taskId: 'fixture-task-${i % 1000}',
                title: 'Synthetic work history',
                start: at,
                end: at.add(const Duration(minutes: 10)),
                notes: 'Fixture only',
              ).toRow());
        }
        await batch.commit(noResult: true);
      });
      expect(
          (await db.rawQuery('SELECT COUNT(*) FROM tasks'))
              .single
              .values
              .single,
          1000);
      expect(
          (await db.rawQuery('SELECT COUNT(*) FROM logs')).single.values.single,
          10000);

      // Use the normal public store APIs and an on-disk database. These are
      // distinct writes with the application change stream unsubscribed, so
      // the measurements end at durable store completion, before UI refresh.
      final times = <int>[];
      for (var trial = 0; trial < 20; trial++) {
        final isTask = trial.isEven;
        final timer = Stopwatch()..start();
        if (isTask) {
          await store.saveTask(PilotTask(
            id: 'trial-task-$trial',
            title: 'Trial task $trial',
            category: 'Benchmark',
            steps: [PilotStep(id: 'trial-step-$trial', title: 'Read')],
            actionCompletion: true,
          ));
        } else {
          final at = start.add(Duration(minutes: trial));
          await store.saveLog(PilotLog(
            id: 'trial-log-$trial',
            taskId: 'fixture-task-0',
            title: 'Trial log $trial',
            start: at,
            end: at.add(const Duration(minutes: 5)),
          ));
        }
        timer.stop();
        times.add(timer.elapsedMicroseconds);
        debugPrint('Q04 host save trial ${trial + 1}/20 '
            'kind=${isTask ? 'task' : 'log'} '
            'elapsed_us=${timer.elapsedMicroseconds}');
      }
      final sorted = [...times]..sort();
      final withinBudget = times.where((value) => value <= 1000000).length;
      debugPrint('Q04 host SQLite store completion: $withinBudget/20 '
          'within one second, median_us=${(sorted[9] + sorted[10]) ~/ 2}, '
          'p95_us=${sorted[18]}, max_us=${sorted.last}. '
          'This does not measure visible feedback on the Android phone.');
      expect(withinBudget, greaterThanOrEqualTo(19));

      // The full-list read path is reported independently because current
      // screens reload history after a save. This excludes layout/rendering.
      final reads = Stopwatch()..start();
      final tasks = await store.tasks();
      final logs = await store.logs();
      reads.stop();
      expect(tasks.length, 1010);
      expect(logs.length, 10010);
      debugPrint('Q04 host full-list read (not included in save timings): '
          '${tasks.length} tasks, ${logs.length} logs, '
          'elapsed_us=${reads.elapsedMicroseconds}');
    } finally {
      await store.close();
      await deleteDatabase(path);
      await directory.delete();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
