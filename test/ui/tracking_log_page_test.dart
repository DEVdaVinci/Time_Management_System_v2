import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/tracking.dart';
import 'package:time_management_system/ui/activity_log_editor.dart';
import 'package:time_management_system/ui/log_time_field.dart';
import 'package:time_management_system/ui/tracking_log_page.dart';
import 'package:time_management_system/ui/day_builder.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 70)));
  }
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await tester.pump();
  await tester.tap(finder.first);
  await _settle(tester);
}

Finder _field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label);

Future<SQLitePilotStore> _open(WidgetTester tester) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  await tester.binding.setSurfaceSize(const Size(420, 1000));
  return (await tester
      .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath)))!;
}

Future<void> _close(WidgetTester tester, SQLitePilotStore store) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await tester.runAsync(store.close);
  await tester.binding.setSurfaceSize(null);
}

Future<void> _show(WidgetTester tester, SQLitePilotStore store,
    ChooseLogSubjects choose) async {
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: TrackingLogPage(
              store: store, tracking: store.tracking, choose: choose))));
  await _settle(tester);
}

void main() {
  testWidgets('build, preview and apply an independent day on a phone screen',
      (tester) async {
    final store = await _open(tester);
    try {
      await tester.runAsync(
          () => store.saveTask(const PilotTask(id: 'eat', title: 'Breakfast')));
      final options = (await tester.runAsync(() => PlanChoices.load(store)))!;
      await tester.pumpWidget(
          MaterialApp(home: DayBuilder(store, DateTime(2026, 12, 3), options)));
      await _tap(tester, find.text('Add block'));
      await tester.enterText(_field('Block name'), 'Morning');
      await _tap(tester, find.text('Add group'));
      await _tap(tester, find.text('Add items'));
      await _tap(tester, find.text('Breakfast'));
      await _tap(tester, find.text('Add (1)'));
      await _tap(tester, find.text('Done'));
      await _tap(tester, find.text('Preview day'));
      await _tap(tester, find.text('Apply day'));
      final result = (await tester.runAsync(store.dayPlans))!.single;
      expect(result.blocks.single.name, 'Morning');
      expect(result.blocks.single.items.single.selected, 'eat');
    } finally {
      await _close(tester, store);
    }
  });

  testWidgets('choosing an earlier start keeps every overlapping timer alive',
      (tester) async {
    final store = await _open(tester);
    try {
      final now = DateTime.now().subtract(const Duration(minutes: 40));
      final a = CurrentActivity(id: 'a', title: 'One', startedAt: now);
      final b = CurrentActivity(
          id: 'b',
          title: 'Two',
          startedAt: now.add(const Duration(minutes: 10)));
      await tester.runAsync(() async {
        await store.tracking.startActivities([a]);
        await store.tracking.startActivities([b]);
      });
      await _show(tester, store, (_, __) async => const [LogSubject('New')]);
      await _tap(tester, find.text('Start activity'));
      await _tap(tester, find.textContaining('Earliest activity'));
      expect(find.byIcon(Icons.close), findsNothing);
      await _tap(tester, find.widgetWithText(FilledButton, 'Start'));
      final current =
          (await tester.runAsync(store.tracking.currentActivities))!;
      expect(current, hasLength(3));
      expect(
          current
              .singleWhere((e) => e.title == 'New')
              .startedAt
              .millisecondsSinceEpoch,
          now.millisecondsSinceEpoch);
      expect(await tester.runAsync(store.logs), isEmpty);
    } finally {
      await _close(tester, store);
    }
  });

  testWidgets('starts concurrent activities, ends selection, and links capture',
      (tester) async {
    final store = await _open(tester);
    try {
      await tester.runAsync(() async {
        await store.saveTask(const PilotTask(id: 'focus', title: 'Focus'));
        await store.saveTask(const PilotTask(id: 'linked', title: 'Linked'));
      });
      var next = const [LogSubject('Focus', taskId: 'focus')];
      await _show(tester, store, (_, __) async => next);
      await _tap(tester, find.text('Start activity'));
      await _tap(tester, find.widgetWithText(FilledButton, 'Start'));
      expect(
          (await tester.runAsync(store.tracking.currentActivities))!
              .single
              .taskId,
          'focus');
      await _tap(tester, find.text('Quick capture'));
      await tester.enterText(_field('What are you doing?'), 'Unsorted');
      await _tap(tester, find.widgetWithText(FilledButton, 'Start'));
      expect(find.text('Which current activities are ending?'), findsOneWidget);
      expect(find.byIcon(Icons.close), findsOneWidget);
      await _tap(tester, find.text('Continue all'));
      await _tap(tester, find.widgetWithText(FilledButton, 'Start'));
      final concurrent =
          (await tester.runAsync(store.tracking.currentActivities))!;
      expect(concurrent.map((item) => item.title),
          unorderedEquals(['Focus', 'Unsorted']));
      final provisional =
          concurrent.singleWhere((item) => item.title == 'Unsorted');
      next = const [LogSubject('Linked', taskId: 'linked')];
      await _tap(tester, find.text('Unsorted'));
      expect(find.text('Edit activity'), findsOneWidget);
      await _tap(tester, find.byIcon(Icons.link));
      await _tap(tester, find.text('Save'));
      final linked = (await tester.runAsync(store.tracking.currentActivities))!
          .singleWhere((item) => item.id == provisional.id);
      expect(linked.taskId, 'linked');
      expect(linked.startedAt, provisional.startedAt);
      final focusRow = find
          .ancestor(of: find.text('Focus'), matching: find.byType(Row))
          .first;
      await _tap(
          tester,
          find.descendant(
              of: focusRow, matching: find.byIcon(Icons.circle_outlined)));
      await _tap(tester, find.text('End selected'));
      expect(
          (await tester.runAsync(store.tracking.currentActivities))!.single.id,
          linked.id);
      expect((await tester.runAsync(store.logs))!.single.taskId, 'focus');
      await _tap(tester, find.text('End all'));
      expect(await tester.runAsync(store.tracking.currentActivities), isEmpty);
      expect((await tester.runAsync(store.logs))!.map((log) => log.taskId),
          unorderedEquals(['focus', 'linked']));
    } finally {
      await _close(tester, store);
    }
  });

  testWidgets(
      'just finished uses previous boundary and accepts numeric duration',
      (tester) async {
    final store = await _open(tester);
    try {
      final end = DateTime.now().subtract(const Duration(minutes: 28));
      await tester.runAsync(() => store.saveLog(PilotLog(
          id: 'previous',
          title: 'Previous',
          start: end.subtract(const Duration(minutes: 10)),
          end: end)));
      await _show(tester, store, (_, __) async => null);
      await _tap(tester, find.text('Just finished'));
      final fields =
          tester.widgetList<LogTimeField>(find.byType(LogTimeField)).toList();
      expect(fields.first.value.millisecondsSinceEpoch,
          end.millisecondsSinceEpoch);
      expect(fields.last.value.isAfter(end), isTrue);
      await tester.enterText(_field('Quick capture title'), 'Manual');
      final duration = _field('Duration (minutes)');
      await tester.ensureVisible(duration);
      await tester.pump();
      await tester.enterText(duration, '12');
      await tester.pump();
      await _tap(tester, find.text('Save'));
      final log = (await tester.runAsync(store.logs))!
          .singleWhere((log) => log.title == 'Manual');
      expect(log.end.difference(log.start), const Duration(minutes: 12));
      expect(log.taskId, isNull);
    } finally {
      await _close(tester, store);
    }
  });

  testWidgets('waking day presents sleep interruption and cancel transitions',
      (tester) async {
    final store = await _open(tester);
    try {
      final now = DateTime.now();
      await tester.runAsync(() async {
        await store.tracking.savePreferences(
            const TrackingPreferences(dayMode: TrackingDayMode.waking));
        await store.tracking.recordSleepEvent(SleepEvent(
            id: 'w',
            kind: SleepEventKind.wake,
            at: now.subtract(const Duration(hours: 3))));
      });
      await _show(tester, store, (_, __) async => null);
      expect(find.textContaining('Waking day ·'), findsOneWidget);
      await _tap(tester, find.text('Go to bed'));
      await _tap(tester, find.text('Record'));
      expect(find.text('Sleep phase in progress'), findsOneWidget);
      await _tap(tester, find.text('Wake temporarily'));
      await _tap(tester, find.text('Record'));
      expect(find.text('Sleep interrupted'), findsOneWidget);
      await _tap(tester, find.text('Return to sleep'));
      await _tap(tester, find.text('Record'));
      expect(find.text('Sleep phase in progress'), findsOneWidget);
      await _tap(tester, find.text('Cancel bedtime'));
      expect(find.text('Go to bed'), findsOneWidget);
      final sessions = (await tester.runAsync(store.tracking.sleepSessions))!;
      expect(sessions.single.canceled, isTrue);
      expect(sessions.single.interruptions, hasLength(1));
      final days = (await tester.runAsync(store.tracking.wakingDays))!;
      expect(days.single.end, isNull);
      await tester.runAsync(() => store.tracking.savePreferences(
          const TrackingPreferences(dayMode: TrackingDayMode.calendar)));
      await _settle(tester);
      expect(find.textContaining('Waking day ·'), findsNothing);
    } finally {
      await _close(tester, store);
    }
  });

  testWidgets('time field numeric edits validate and step across midnight',
      (tester) async {
    var value = DateTime(2026, 12, 10, 23, 59);
    final key = GlobalKey<FormState>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
                data: const MediaQueryData(alwaysUse24HourFormat: true),
                child: StatefulBuilder(
                    builder: (_, update) => Form(
                        key: key,
                        child: LogTimeField(
                            label: 'Start',
                            value: value,
                            onChanged: (newValue) =>
                                update(() => value = newValue))))))));
    await _tap(tester, find.byTooltip('Increase start minute'));
    expect(value, DateTime(2026, 12, 11));
    await tester.enterText(_field('Hour'), '9');
    await tester.enterText(_field('Minute'), '35');
    await tester.pump();
    expect(value, DateTime(2026, 12, 11, 9, 35));
    await tester.enterText(_field('Minute'), '64');
    expect(key.currentState!.validate(), isFalse);
    expect(value, DateTime(2026, 12, 11, 9, 35));
  });
}
