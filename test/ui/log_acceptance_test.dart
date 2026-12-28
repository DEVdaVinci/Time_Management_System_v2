import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/tracking.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/ui/activity_log_editor.dart';
import 'package:time_management_system/ui/log_time_field.dart';
import 'package:time_management_system/ui/tracking_log_page.dart';

Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label);

Future<void> drain(WidgetTester tester) async {
  // FFI callbacks complete on the real clock; advance Flutter in between
  // replies so an in-flight transaction can complete before verification.
  for (var i = 0; i < 4; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 45)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
}

Future<void> tap(WidgetTester tester, Finder target) async {
  expect(target, findsWidgets);
  await Scrollable.ensureVisible(tester.element(target.first), alignment: 0.45);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Future<void> ready(WidgetTester tester, Finder target, {int count = 1}) async {
  for (var i = 0; i < 70; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (target.evaluate().length >= count) {
      await tester.pumpAndSettle();
      return;
    }
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
  }

  expect(target, findsAtLeastNWidgets(count));
}

Future<void> screen(
    WidgetTester tester, Future<void> Function(SQLitePilotStore db) verify,
    {bool compact = true}) async {
  final db = (await tester
      .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath)))!;
  try {
    await tester.binding.setSurfaceSize(const Size(390, 880));
    await tester.runAsync(() => db.tracking.savePreferences(
        TrackingPreferences(compact: compact, intervalMinutes: 60)));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: TrackingLogPage(
                store: db,
                tracking: db.tracking,
                choose: (_, __) async => null))));
    await ready(tester, find.text('Quick capture'));
    await verify(db);
  } finally {
    await drain(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.runAsync(db.close);
    await tester.binding.setSurfaceSize(null);
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  testWidgets(
      'quick capture preserves last completed end, validates fields, and reuses the chosen identity',
      (tester) async {
    await screen(tester, (db) async {
      final previous =
          DateTime.now().subtract(const Duration(days: 1, minutes: 12));
      await tester.runAsync(() => db.saveLog(PilotLog(
          id: 'past',
          title: 'Old log',
          start: previous.subtract(const Duration(minutes: 12)),
          end: previous)));
      await tap(tester, find.text('Quick capture'));
      await ready(tester, find.byType(AlertDialog));
      await tester.enterText(field('What are you doing?'), 'Trip to store');
      await tester.pumpAndSettle();
      await tester.enterText(field('Minute'), '88');
      await tap(tester, find.widgetWithText(FilledButton, 'Start'));
      expect(find.text('Invalid'), findsOneWidget);
      final last = find.textContaining('Last log end');
      await tap(tester, last);
      await tap(tester, find.widgetWithText(FilledButton, 'Start'));
      await ready(tester, find.text('Trip to store'));
      final started =
          (await tester.runAsync(db.tracking.currentActivities))!.single;
      expect(started.startedAt.millisecondsSinceEpoch,
          previous.millisecondsSinceEpoch);
      expect(started.definitionId, isNotNull);
      await tap(tester, find.text('Quick capture'));
      await ready(tester, find.byType(AlertDialog));
      await tester.enterText(field('What are you doing?'), 'Trip to store');
      await tester.pumpAndSettle();
      expect(find.text('Start new'), findsOneWidget);
      await tap(
          tester,
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(ListTile)));
      await tester.enterText(field('Notes (optional)'), 'Groceries');
      await tester.pump();
      await tap(tester, find.widgetWithText(FilledButton, 'Start'));
      await ready(tester, find.text('Continue all'));
      await tap(tester, find.text('Continue all'));
      await tap(tester, find.widgetWithText(FilledButton, 'Start'));
      await ready(tester, find.byIcon(Icons.stop_circle_outlined), count: 2);
      final open = (await tester.runAsync(db.tracking.currentActivities))!;
      expect(open, hasLength(2));
      expect(open.last.definitionId, started.definitionId);
      expect(open.last.notes, 'Groceries');
      expect(await tester.runAsync(db.planning.definitions), hasLength(1));
      // Updating through Planning should refresh the visible timers without
      // visiting the log editor to force a reload.
      await tester.runAsync(() => db.planning.saveDefinition(WorkDefinition(
          id: started.definitionId!,
          title: 'Grocery pickup',
          kind: WorkKind.action)));
      await ready(
          tester,
          find.descendant(
              of: find.byType(ListTile), matching: find.text('Grocery pickup')),
          count: 2);
      expect(find.text('Trip to store'), findsNothing);
      final recurring = (await tester.runAsync(db.tracking.currentActivities))!;
      expect(recurring.every((r) => r.definitionId == started.definitionId),
          isTrue);
      expect(recurring.last.notes, 'Groceries');
    });
  });
  for (final compact in [true, false]) {
    testWidgets(
        'running edits cancel or finish explicitly; the timeline preserves identity (compact=$compact)',
        (tester) async {
      await screen(tester, (db) async {
        final at = DateTime.now().subtract(const Duration(minutes: 25));
        final current = CurrentActivity(
            id: 'open', title: 'Running', startedAt: at, notes: 'Original');
        await tester.runAsync(() => db.tracking.startActivities([current]));
        await ready(tester, find.text('Running'));
        await tap(tester, find.text('Running').first);
        await ready(tester, find.text('Edit activity'));
        await tester.enterText(field('Quick capture title'), 'Discard');
        await tap(tester, find.text('Cancel'));
        expect(
            (await tester.runAsync(db.tracking.currentActivities))!
                .single
                .title,
            'Running');
        await tap(tester, find.text('Running').first);
        await ready(tester, find.text('Edit activity'));
        await tester.enterText(field('Quick capture title'), 'Corrected');
        await tester.enterText(field('Notes (optional)'), 'Instance notes');
        await tester.enterText(field('Steps performed'), 'Order\nPick up');
        await tap(tester, find.byTooltip('Decrease start minute'));
        await tap(tester, find.text('Save'));
        await ready(
            tester,
            find.descendant(
                of: find.byType(ListTile), matching: find.text('Corrected')));
        final edited =
            (await tester.runAsync(db.tracking.currentActivities))!.single;
        expect(edited.id, 'open');
        expect(edited.startedAt.millisecondsSinceEpoch,
            at.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch);
        expect(edited.notes, 'Instance notes');
        expect(edited.performedSteps, ['Order', 'Pick up']);
        expect(await tester.runAsync(db.logs), isEmpty);
        await tap(tester, find.text('Corrected').last);
        await ready(tester, find.text('Edit activity'));
        await tap(tester, find.text('Finish activity'));
        await tap(tester, find.byTooltip('Decrease end minute'));
        await tap(tester, find.text('Save'));
        await drain(tester);
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(0);
        await tester.pump();
        await ready(tester, find.text('Nothing is running.'));
        final logged = (await tester.runAsync(db.logs))!.single;
        expect(logged.id, 'open');
        expect(logged.performedSteps, edited.performedSteps);
        expect(logged.start, edited.startedAt);
        await tester.scrollUntilVisible(find.text('Corrected').last, 300,
            scrollable: find.byType(Scrollable).first);
        await tap(tester, find.text('Corrected').last);
        await ready(tester, find.text('Edit activity'));
        await tester.enterText(field('Duration (minutes)'), '17');
        await tester.pump();
        await tap(tester, find.text('Save'));
        await drain(tester);
        final changed = (await tester.runAsync(db.logs))!.single;
        expect(changed.id, logged.id);
        expect(changed.end, logged.end);
        expect(
            changed.end.difference(changed.start), const Duration(minutes: 17));
        expect(changed.notes, 'Instance notes');
        expect(changed.performedSteps, logged.performedSteps);
      }, compact: compact);
    });
  }

  testWidgets(
      'start instead opens a timer only when a new log cannot end after the chosen time',
      (tester) async {
    await screen(tester, (db) async {
      await tap(tester, find.text('Log past activity'));
      await ready(tester, find.byType(LogTimeField));
      await tester.enterText(field('Quick capture title'), 'In progress');
      await tester.pumpAndSettle();
      await tap(tester, find.byType(ActionChip).first);
      await tap(tester, find.text('Start instead'));
      await ready(
          tester,
          find.descendant(
              of: find.byType(ListTile), matching: find.text('In progress')));
      expect(
          (await tester.runAsync(db.tracking.currentActivities))!.single.title,
          'In progress');
      expect(await tester.runAsync(db.logs), isEmpty);
    });
  });

  testWidgets(
      'overlapping approximate bounds can be saved without changing times or following the Start instead branch',
      (tester) async {
    final start = DateTime.now().subtract(const Duration(hours: 1));
    final original = PilotLog(
        id: 'ambiguous',
        title: 'Travel',
        start: start,
        end: start,
        latestEnd: start.add(const Duration(minutes: 10)));
    PilotLog? saved;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (ctx) => FilledButton(
                onPressed: () async {
                  saved = await editActivityLog(ctx,
                      choose: (_, __) async => null,
                      start: start,
                      end: start,
                      existing: original,
                      startInstead: (_) =>
                          throw StateError('Existing activity was started.'));
                },
                child: const Text('Open')))));
    await tap(tester, find.text('Open'));
    await tester.enterText(field('Notes (optional)'), 'Near noon');
    await tap(tester, find.text('Save'));
    expect(saved!.id, original.id);
    expect(saved!.start, start);
    expect(saved!.end, start);
    expect(saved!.latestEnd, original.latestEnd);
    expect(saved!.notes, 'Near noon');
  });

  testWidgets(
      'start decisions honor preferences and recover from invalid time entry',
      (tester) async {
    final now = DateTime.now();
    final previous = now.subtract(const Duration(hours: 24));
    final items = [
      CurrentActivity(id: 'a', title: 'Reading', startedAt: previous),
      CurrentActivity(
          id: 'b',
          title: 'Music',
          startedAt: now.subtract(const Duration(hours: 1)))
    ];
    StartDecision? decision;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (ctx) => FilledButton(
                onPressed: () async {
                  decision = await chooseEndings(ctx, null, items,
                      times: {'Session start': previous}, defaultEnd: false);
                },
                child: const Text('Open')))));
    await tap(tester, find.text('Open'));
    expect(find.byIcon(Icons.close), findsNothing);
    await tap(tester, find.text('End all'));
    expect(find.byIcon(Icons.close), findsNWidgets(2));
    await tester.enterText(field('Minute'), '71');
    await tap(tester, find.widgetWithText(FilledButton, 'Start'));
    expect(find.text('Invalid'), findsOneWidget);
    await tap(tester, find.textContaining('Session start'));
    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.text('Invalid'), findsNothing);
    await tap(tester, find.widgetWithText(FilledButton, 'Start'));
    expect(decision!.at, previous);
    expect(decision!.ids, isEmpty);
  });
}
