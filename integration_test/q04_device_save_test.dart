import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/calendar_time.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/ui/pilot_home.dart';

Finder _field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label);

Finder _row(String title) => find.widgetWithText(ListTile, title);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _tab(WidgetTester tester, String label) => _tap(
    tester,
    find.descendant(
        of: find.byType(NavigationBar), matching: find.text(label)));

Future<int> _measureSave(
    WidgetTester tester, Finder finalButton, String updatedTitle) async {
  await tester.ensureVisible(finalButton);
  final timer = Stopwatch()..start();
  await tester.tap(finalButton);
  // A visible updated row confirms both persistence and the subsequent UI
  // refresh. Poll rendered frames using a monotonic, real elapsed clock.
  while (_row(updatedTitle).hitTestable().evaluate().isEmpty &&
      timer.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  timer.stop();
  expect(_row(updatedTitle).hitTestable(), findsOneWidget,
      reason: 'Saved row did not become visible');
  await tester.pumpAndSettle();
  return timer.elapsedMicroseconds;
}

Future<void> _seed(Database db) async {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 9);
  final history = today.subtract(const Duration(days: 200));
  await db.transaction((tx) async {
    final batch = tx.batch();
    for (var i = 0; i < 1000; i++) {
      batch.insert('tasks', {
        'id': 'fixture-task-$i',
        'title': i == 0 ? 'Q04 task initial' : 'Fixture task $i',
        'description': 'Synthetic task for benchmark',
        'purpose': 'Measure local save latency',
        'priority': i % 4,
        'dueAt': stamp(
            i == 0 ? DateTime(2000) : history.add(Duration(days: i ~/ 10))),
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
      final at = i == 0 ? today : history.add(Duration(minutes: i * 15));
      batch.insert(
          'logs',
          PilotLog(
            id: 'fixture-log-$i',
            taskId: 'fixture-task-${i % 1000}',
            title: i == 0 ? 'Q04 log initial' : 'Synthetic work history',
            start: at,
            end: at.add(const Duration(minutes: 10)),
            notes: 'Fixture only',
          ).toRow());
    }
    await batch.commit(noResult: true);
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  initializeCalendarTime();

  testWidgets('Q04 saves visibly on a physical device', (tester) async {
    // Never open, replace or delete the normal application database.
    final path = p.join(await getDatabasesPath(), 'q04-${newId()}.sqlite');
    final store = await SQLitePilotStore.open(path: path);
    try {
      final db = await openDatabase(path);
      await _seed(db);
      expect(await store.tasks(), hasLength(1000));
      expect(await store.logs(), hasLength(10000));
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(useMaterial3: true), home: PilotHome(store: store)));
      await tester.pumpAndSettle();

      final times = <int>[];
      var taskTitle = 'Q04 task initial';
      var logTitle = 'Q04 log initial';
      for (var trial = 0; trial < 20; trial++) {
        final isTask = trial.isEven;
        final title = 'Q04 ${isTask ? 'task' : 'log'} trial ${trial + 1}';
        int elapsed;
        if (isTask) {
          await _tab(tester, 'Tasks');
          await _tap(tester, _row(taskTitle));
          await tester.enterText(_field('Title'), title);
          await tester.pumpAndSettle();
          elapsed = await _measureSave(tester, find.text('Save'), title);
          taskTitle = title;
        } else {
          await _tab(tester, 'Log');
          await _tap(tester, _row(logTitle));
          await tester.enterText(_field('Activity'), title);
          await tester.pumpAndSettle();
          await _tap(tester, find.text('Save'));
          // Exact logging confirms a date and time for each endpoint. The
          // final OK is the actual commit action and is the timing start.
          for (var picker = 0; picker < 3; picker++) {
            await _tap(tester, find.text('OK'));
          }
          elapsed = await _measureSave(tester, find.text('OK'), title);
          logTitle = title;
        }
        times.add(elapsed);
        debugPrint('Q04 device UI trial ${trial + 1}/20 '
            'kind=${isTask ? 'task' : 'log'} elapsed_us=$elapsed');
      }
      final sorted = [...times]..sort();
      final withinBudget = times.where((value) => value <= 1000000).length;
      debugPrint('Q04 device UI save feedback: $withinBudget/20 '
          'within one second, median_us=${(sorted[9] + sorted[10]) ~/ 2}, '
          'p95_us=${sorted[18]}, max_us=${sorted.last}');
      expect(withinBudget, greaterThanOrEqualTo(19));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await store.close();
      await deleteDatabase(path);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
