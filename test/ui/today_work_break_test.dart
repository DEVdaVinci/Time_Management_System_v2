import 'package:flutter/material.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/voice_commands.dart';
import 'package:time_management_system/ui/pilot_home.dart';
import 'package:time_management_system/ui/day_builder.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/tracking.dart';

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

Future<void> _home(WidgetTester tester, SQLitePilotStore db) async {
  await tester.pumpWidget(MaterialApp(
      home:
          PilotHome(store: db, planning: db.planning, tracking: db.tracking)));
  await _settle(tester);
}

void main() {
  testWidgets(
      'Today shows completed Work once and leaves room for simultaneous sessions',
      (tester) async {
    final db = await _open(tester);
    try {
      final now = DateTime.now();
      final from = DateTime(now.year, now.month, now.day);
      final at = from.add(const Duration(minutes: 5));
      await tester.runAsync(() async {
        await db.saveShared('goal', 'Coursework', 'task', WorkRule.include);
        await db.saveShared('break', 'Stretch', 'action', WorkRule.exclude);
        for (final n in [0, 10]) {
          await db.saveLog(PilotLog(
              id: 'l$n',
              taskId: 'goal',
              title: 'Coursework',
              start: at.add(Duration(minutes: n)),
              end: at.add(Duration(minutes: n + 20))));
        }
        await db.saveLog(PilotLog(
            id: 'personal',
            definitionId: 'break',
            title: 'Stretch',
            start: at,
            end: at.add(const Duration(hours: 1))));
        await db.saveLog(PilotLog(
            id: 'prior',
            taskId: 'goal',
            title: 'Coursework',
            start: from.subtract(const Duration(minutes: 25)),
            end: from));
        await db.saveDay(DayPlan('day', 'Practice', from, [
          DayBlock(
              id: 'first',
              name: 'Morning',
              minute: 0,
              minutes: 1440,
              type: 'Break',
              groups: [
                PlanGroup(
                    items: [PlanItem('object:goal'), PlanItem('object:break')])
              ])
        ]));
      });
      await _home(tester, db);
      expect(find.text('Work since midnight'), findsOneWidget);
      expect(find.textContaining('Schedule adherence'), findsOneWidget);
      final loggedMinutes =
          DateTime.now().difference(at).inMinutes.clamp(0, 30);
      expect(find.text('0h ${loggedMinutes}m'), findsOneWidget);
      expect(find.textContaining('Morning'), findsWidgets);
      await tester.ensureVisible(find.textContaining('Morning').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('included by you'), findsWidgets);
      expect(find.textContaining('Excluded from Work'), findsWidgets);
      await _tap(
          tester,
          find.descendant(
              of: find.byType(NavigationBar), matching: find.text('Log')));
      await _tap(
          tester,
          find.descendant(
              of: find.byType(NavigationBar), matching: find.text('Today')));
      expect(find.text('Work since midnight'), findsOneWidget);
      expect(find.textContaining('Schedule adherence'), findsOneWidget);
      expect(find.text('0h ${loggedMinutes}m'), findsOneWidget);
    } finally {
      await _close(tester, db);
    }
  });

  for (final scheduled in [false, true]) {
    testWidgets(
        '${scheduled ? "Scheduled" : "Manual"} Break cancellation, selected endings and resumption',
        (tester) async {
      final db = await _open(tester);
      try {
        final now = DateTime.now();
        await tester.runAsync(() async {
          await db.saveTask(const PilotTask(id: 'goal', title: 'Training'));
          if (scheduled) {
            final today = DateTime(now.year, now.month, now.day);
            await db.saveDay(DayPlan('today', 'Recovery', today, [
              DayBlock(
                  id: 'rest',
                  name: 'Stretch',
                  minute: 0,
                  minutes: 1440,
                  type: 'Break')
            ]));
          }
          await db.startSession(PilotSession(
              id: 'work',
              startedAt: now.subtract(const Duration(hours: 1)),
              taskId: 'goal'));
          await db.tracking.savePreferences(
              const TrackingPreferences(defaultEndCurrent: false));
          await db.tracking.startActivities([
            for (final name in ['Writing', 'Music'])
              CurrentActivity(
                  id: name,
                  title: name,
                  startedAt: now.subtract(const Duration(minutes: 8)))
          ]);
        });
        await _home(tester, db);
        final guidance = find.byType(BlockGuidance);
        final start =
            find.descendant(of: guidance, matching: find.text('Start break'));
        final dialog = find.byType(AlertDialog);
        for (final confirm in [false, true]) {
          if (scheduled) {
            await tester.scrollUntilVisible(start, 180,
                scrollable: find.byType(Scrollable).first, maxScrolls: 12);
            await tester.pumpAndSettle();
            expect(start, findsOneWidget);
            await _tap(tester, start);
          } else {
            await _tap(tester, find.text('Break'));
          }
          await _tap(tester, find.text('5 minutes'));
          expect(
              find.descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byIcon(Icons.close)),
              findsNothing);
          await _tap(
              tester,
              find.descendant(
                  of: find.byType(AlertDialog),
                  matching: find.text('Writing')));
          expect(
              find.descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byIcon(Icons.close)),
              findsOneWidget);
          await _tap(
              tester,
              find.descendant(
                  of: dialog,
                  matching: find.text(confirm ? 'Start break' : 'Cancel')));
          expect(dialog, findsNothing);
          if (!confirm) {
            expect(await tester.runAsync(db.logs), isEmpty);
            final original = (await tester.runAsync(db.sessions))!.single;
            expect(original.id, 'work');
            expect(original.endedAt, isNull);
            if (scheduled) expect(start, findsOneWidget);
            expect(await tester.runAsync(db.tracking.currentActivities),
                hasLength(2));
          }
        }
        final active =
            (await tester.runAsync(db.tracking.currentActivities))!.single;
        final session = (await tester.runAsync(db.sessions))!
            .singleWhere((x) => x.endedAt == null);
        final ended = (await tester.runAsync(db.logs))!.single;
        expect(active.title, 'Music');
        expect(ended.title, 'Writing');
        expect(session.startedAt, ended.end);
        expect(session.mode, 'break');
        expect(session.resumeTaskId, 'goal');
        expect(session.plannedEnd!.difference(session.startedAt),
            const Duration(minutes: 5));
        if (scheduled) {
          expect(
              find.descendant(
                  of: guidance, matching: find.textContaining('On break')),
              findsOneWidget);
          expect(start, findsNothing);
          await tester.scrollUntilVisible(find.text('Resume work'), -180,
              scrollable: find.byType(Scrollable).first, maxScrolls: 12);
          await tester.pumpAndSettle();
        }
        expect(find.textContaining(RegExp(r'^\d+:\d{2} remaining$')),
            findsOneWidget);
        await _tap(tester, find.text('Resume work'));
        final sessions = (await tester.runAsync(db.sessions))!;
        final resumed = sessions.singleWhere((s) => s.endedAt == null);
        expect(resumed.taskId, 'goal');
        expect(resumed.mode, 'active');
        expect(sessions.singleWhere((s) => s.id == 'work').endedAt,
            session.startedAt);
        expect(sessions.singleWhere((s) => s.id == session.id).endedAt,
            resumed.startedAt);
        expect(await tester.runAsync(db.logs), hasLength(1));
        if (scheduled) {
          await tester.scrollUntilVisible(start, 180,
              scrollable: find.byType(Scrollable).first, maxScrolls: 12);
          await tester.pumpAndSettle();
          expect(start, findsOneWidget);
        }
        expect(
            (await tester.runAsync(db.tracking.currentActivities))!.single.id,
            active.id);
      } finally {
        await _close(tester, db);
      }
    });
  }

  test('typed and voice Break requests respect canceled confirmation',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final db = await SQLitePilotStore.open(path: inMemoryDatabasePath);
    try {
      int? asked;
      final voice = VoiceCommands(db, requestBreak: (n) async {
        asked = n;
        return false;
      });
      expect(
          await voice.submit('start a break 15 minutes'), contains('canceled'));
      expect(asked, 15);
      expect(voice.pending, isFalse);
      final at = DateTime.now();
      final day = DateTime(at.year, at.month, at.day);
      await db.saveDay(DayPlan('agenda', 'Calendar', day, [
        DayBlock(id: 'b', name: 'Read the plan', minute: 0, minutes: 1440)
      ]));
      final schedule = await voice.submit("read today's schedule");
      expect(schedule, contains('Read the plan'));
      expect(schedule, isNot(contains('plan:b')));
      expect(await db.sessions(), isEmpty);
    } finally {
      await db.close();
    }
  });
}
