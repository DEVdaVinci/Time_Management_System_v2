import 'package:flutter/material.dart';
import 'package:time_management_system/domain/templates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/ui/day_builder.dart';

Future<void> settle(WidgetTester t) async {
  await t.pumpAndSettle();
  for (var i = 0; i < 4; i++) {
    await t
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 65)));
    await t.pump(const Duration(milliseconds: 100));
  }
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  expect(f, findsWidgets, reason: 'Expected tap target: $f');
  await t.ensureVisible(f.first);
  await t.pump();
  await t.tap(f.first);
  await settle(t);
}

typedef Scenario = Future<void> Function(
    WidgetTester t, SQLitePilotStore db, PlanChoices options);
void scenario(String name, Scenario exercise) {
  testWidgets(name, (t) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await t.binding.setSurfaceSize(const Size(380, 800));
    final db = (await t
        .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath)))!;
    try {
      final options = (await t.runAsync(() async {
        await db.saveTask(const PilotTask(id: 'food', title: 'Breakfast'));
        await db.saveTask(const PilotTask(id: 'read', title: 'Read'));
        return PlanChoices.load(db);
      }))!;
      await exercise(t, db, options);
    } finally {
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      await t.runAsync(db.close);
      await t.binding.setSurfaceSize(null);
    }
  });
}

final day = DateTime(2026, 12, 7);
DayPlan makePlan({String type = 'Routine'}) =>
    DayPlan('day:2026-12-07', '2026-12-07', day, [
      DayBlock(
          id: 'a',
          name: 'Wake',
          type: type,
          minute: 540,
          minutes: 30,
          window: 30,
          groups: [
            PlanGroup(items: [
              PlanItem('object:food', required: false, minutes: 15),
              PlanItem('object:read', minutes: 20),
            ]),
            PlanGroup(ordered: false, items: [PlanItem('category:*')])
          ]),
      DayBlock(
          id: 'b',
          name: 'Continue',
          after: 'a',
          offset: 5,
          minute: 0,
          minutes: 10,
          groups: [
            PlanGroup(items: [PlanItem('object:read')])
          ]),
      DayBlock(id: 'c', name: 'Goal', after: 'b', minute: 0, groups: [
        PlanGroup(items: [PlanItem('object:food')])
      ]),
    ]);

void main() {
  scenario('editing tomorrow preserves the morning, template and appointment',
      (t, db, options) async {
    final morning = DayPlan('day:2026-12-07', 'Monday morning', day, [
      DayBlock(
          id: 'exercise',
          name: 'Exercise',
          minute: 420,
          minutes: 30,
          window: 30,
          groups: [
            PlanGroup(
                items: [PlanItem('object:walk', minutes: 30, status: 'done')])
          ]),
      DayBlock(
          id: 'routine',
          name: 'Get ready',
          minute: 480,
          minutes: 45,
          groups: [
            PlanGroup(
                items: [PlanItem('object:food'), PlanItem('object:read')]),
            PlanGroup(ordered: false, items: [
              PlanItem('object:walk', required: false),
              PlanItem('object:read', required: false)
            ])
          ])
    ]);
    final tomorrow = day.add(const Duration(days: 1));
    final appointment = tomorrow.add(const Duration(hours: 9));
    await t.runAsync(() async {
      await db.saveTask(const PilotTask(id: 'walk', title: 'Walk'));
      await db.saveBlock(PilotBlock(
          id: 'fixed',
          taskId: 'read',
          start: appointment,
          end: appointment.add(const Duration(hours: 1))));
      await db.saveDay(morning);
      await db
          .saveDay(DayPlan('template', 'Morning', null, morning.copyBlocks()));
    });
    final before = (await t.runAsync(db.dayPlans))!;
    final fresh = (await t.runAsync(() => PlanChoices.load(db)))!;
    await t.pumpWidget(MaterialApp(home: DayBuilder(db, tomorrow, fresh)));
    await tap(t, find.text('Copy day'));
    await tap(t, find.text('Monday morning'));
    await tap(t, find.text('Exercise'));
    await t.enterText(
        find.widgetWithText(TextFormField, 'Duration (min)'), '20');
    await tap(t, find.text('Done'));
    await tap(t, find.text('Preview day'));
    expect(find.textContaining('exceeds capacity by 10 min'), findsOneWidget);
    await tap(t, find.textContaining('with conflicts'));
    final after = (await t.runAsync(db.dayPlans))!;
    for (final source in before) {
      expect(
          after.singleWhere((p) => p.id == source.id).toRow(), source.toRow());
    }
    final copy = after.singleWhere((p) => p.date == tomorrow);
    expect(copy.blocks.first.minutes, 20);
    expect(copy.blocks.first.window, 30);
    expect(copy.blocks.first.items.single.pending, isTrue);
    expect(copy.blocks.first.items.single.required, isTrue);
    final routine = copy.blocks.last;
    expect(routine.available.single.selected, 'food');
    expect(routine.groups.last.ordered, isFalse);
    expect(routine.groups.last.items.every((e) => !e.required), isTrue);
    final fixed =
        (await t.runAsync(db.blocks))!.singleWhere((b) => b.id == 'fixed');
    expect(fixed.start, appointment);
    expect(fixed.end, appointment.add(const Duration(hours: 1)));
  });

  scenario(
      'template and copy keep item rules and timings with independent progress',
      (t, db, options) async {
    final p = makePlan();
    p.blocks.first.items.last.choice = 'food';
    p.blocks.first.items.last.status = 'done';
    await t.runAsync(() => db.saveDay(p));
    await t
        .pumpWidget(MaterialApp(home: DayBuilder(db, day, options, source: p)));
    await tap(t, find.text('Save day as template'));
    await t.enterText(find.byType(EditableText), 'Routine');
    await tap(t, find.text('Save'));
    expect(find.text('Template saved'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await settle(t);
    final target = day.add(const Duration(days: 1));
    await t.pumpWidget(MaterialApp(
        home: DayBuilder(db, target, options, key: const ValueKey('target'))));
    await tap(t, find.text('Apply template'));
    await tap(t, find.text('Routine'));
    expect(find.text('Wake'), findsOneWidget);
    await tap(t, find.text('Preview day'));
    expect(find.textContaining('exceeds capacity by 5 min'), findsOneWidget);
    expect(find.textContaining('overlaps'), findsNothing);
    await tap(t, find.textContaining('with conflicts'));
    final saved = (await t.runAsync(db.dayPlans))!;
    final template = saved.singleWhere((e) => e.date == null);
    final savedDay = saved.singleWhere((e) => e.date == target);
    expect(savedDay.blocks.first.items.last.choice, isNull);
    expect(savedDay.blocks.first.items.first.required, isFalse);
    expect(savedDay.blocks.first.groups.last.ordered, isFalse);
    expect(savedDay.blocks[1].after, savedDay.blocks.first.id);
    expect(savedDay.blocks[1].id, isNot(template.blocks[1].id));
    expect(savedDay.blocks[1].offset, 5);
    expect(savedDay.schedule().last.start, DateTime(2026, 12, 8, 9, 45));
    final copyDate = target.add(const Duration(days: 1));
    await t.pumpWidget(MaterialApp(
        key: const ValueKey("route2"),
        home: DayBuilder(db, copyDate, options, key: const ValueKey('copy'))));
    await tap(t, find.text('Copy day'));
    await tap(t, find.text(p.title));
    await tap(t, find.text('Preview day'));
    await tap(t, find.text('Apply with conflicts'));
    final checked = (await t.runAsync(db.dayPlans))!;
    expect(
        checked
            .singleWhere((e) => e.date == copyDate)
            .blocks
            .first
            .items
            .last
            .choice,
        isNull);
    expect(
        checked
            .singleWhere((e) => e.date == day)
            .blocks
            .first
            .items
            .last
            .choice,
        'food');
  });

  scenario(
      'progress, cancellation and break confirmation persist independently',
      (t, db, options) async {
    final p = makePlan(type: 'Break');
    final b = p.blocks.first;
    await t.runAsync(() => db.saveDay(p));
    var breaks = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      BlockGuidance(db, p, b, options, null, startBreak: () async {
        breaks++;
      })
    ]))));
    await tap(t, find.text('Start break'));
    expect(breaks, 1);
    expect(find.textContaining('Waiting'), findsOneWidget);
    await tap(t, find.byType(PopupMenuButton<String>).at(1));
    await tap(t, find.text('Mark complete'));
    expect(find.textContaining('Choose next'), findsOneWidget);
    await tap(t, find.byType(PopupMenuButton<String>).first);
    await tap(t, find.text('Skip'));
    expect(find.textContaining('skipped'), findsOneWidget);
    await tap(t, find.byTooltip('Start activity'));
    await tap(
        t,
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('Breakfast')));
    await tap(t, find.text('Cancel'));
    expect(b.items.last.choice, isNull);
    expect((await t.runAsync(db.tracking.currentActivities))!, isEmpty);
    await tap(t, find.byTooltip('Start activity'));
    await tap(
        t,
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('Breakfast')));
    await tap(t, find.widgetWithText(FilledButton, 'Start'));
    expect((await t.runAsync(db.tracking.currentActivities))!.single.taskId,
        'food');
    expect(
        (await t.runAsync(db.dayPlans))!.single.blocks.first.items.last.choice,
        'food');
    await tap(t, find.byType(PopupMenuButton<String>).last);
    await tap(t, find.text('Mark complete'));
    await tap(t, find.byType(PopupMenuButton<String>).last);
    await tap(t, find.text('Reset'));
    final items =
        (await t.runAsync(db.dayPlans))!.single.blocks.first.items.toList();
    expect(items.last.choice, isNull);
    expect(items.map((i) => i.status), ['skipped', 'done', 'pending']);
  });

  scenario('stale start rolls back the chosen item and current timers',
      (t, db, options) async {
    final p = makePlan();
    final b = p.blocks.first;
    b.items.first.status = 'done';
    b.items.elementAt(1).status = 'done';
    await t.runAsync(() => db.saveDay(p));
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body:
                ListView(children: [BlockGuidance(db, p, b, options, null)]))));
    await tap(t, find.byTooltip('Start activity'));
    await tap(
        t,
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('Breakfast')));
    expect(find.byType(AlertDialog), findsOneWidget);
    final replaced = DayPlan.fromRow(p.toRow());
    replaced.blocks[1].name = 'Edited elsewhere';
    await t.runAsync(() => db.saveDay(replaced));
    await tap(t, find.widgetWithText(FilledButton, 'Start'));
    expect(find.textContaining('plan changed'), findsOneWidget);
    expect(b.items.last.choice, isNull);
    expect((await t.runAsync(db.tracking.currentActivities))!, isEmpty);
    expect((await t.runAsync(db.dayPlans))!.single.blocks[1].name,
        'Edited elsewhere');
  });

  scenario('import routine, warn for existing calendar and preserve on cancel',
      (t, db, options) async {
    await t.runAsync(() async {
      await db.templates.saveTemplate(const RoutineTemplate(
          id: 'r',
          title: 'Anchored',
          capacityMinutes: 60,
          slots: [
            TemplateSlot(
                id: 'e', minutes: 20, taskId: 'food', fixedMinute: 555),
            TemplateSlot(
                id: 'r',
                minutes: 10,
                taskId: 'read',
                relativeMinutes: 15,
                required: false)
          ]));
      await db.saveBlock(PilotBlock(
          id: 'legacy',
          taskId: 'food',
          start: day.add(const Duration(hours: 9, minutes: 20)),
          end: day.add(const Duration(hours: 10))));
    });
    await t.pumpWidget(
        MaterialApp(home: DayBuilder(db, day, options, template: true)));
    await settle(t);
    await tap(t, find.text('Anchored'));
    await tap(t, find.text('Preview day'));
    expect(find.textContaining('overlaps Breakfast'), findsWidgets);
    await tap(t, find.text('Adjust'));
    expect((await t.runAsync(db.blocks))!.single.id, 'legacy');
    await tap(t, find.text('Preview day'));
    await tap(t, find.textContaining('with conflicts'));
    final result = (await t.runAsync(db.dayPlans))!.single;
    expect(result.blocks.last.items.single.required, isFalse);
    expect(result.schedule().first.start, DateTime(2026, 12, 7, 9, 15));
    expect(result.schedule().last.start, DateTime(2026, 12, 7, 9, 50));
    expect((await t.runAsync(db.blocks))!.map((e) => e.id), contains('legacy'));
  });

  scenario(
      'choose several items, set any order, move one and change requirement',
      (t, db, options) async {
    final original = DayBlock(id: 'a', name: 'Focus', minute: 450);
    DayBlock? result;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      result = await Navigator.push<DayBlock>(
                          context,
                          MaterialPageRoute(
                              builder: (_) => BlockEditor(
                                  original, const [], options, db)));
                    },
                    child: const Text('Edit'))))));
    await tap(t, find.text('Edit'));
    await tap(t, find.text('Add group'));
    await tap(t, find.text('Add items'));
    await tap(t, find.text('Breakfast'));
    await tap(t, find.text('Read'));
    await tap(t, find.text('Add (2)'));
    await tap(t, find.text('In order'));
    await tap(t, find.text('Any order').last);
    await tap(t, find.text('Required').first);
    await tap(t, find.byTooltip('Move down').at(1));
    await tap(t, find.text('Done'));
    expect(result!.groups.single.ordered, isFalse);
    expect(result!.items.map((i) => i.selected), ['read', 'food']);
    expect(result!.items.last.required, isFalse);
    expect(result!.available, hasLength(2));
  });

  scenario('an outdated edit cannot overwrite completed progress',
      (t, db, options) async {
    final plan = makePlan();
    await t.runAsync(() => db.saveDay(plan));
    await t.pumpWidget(
        MaterialApp(home: DayBuilder(db, day, options, source: plan)));
    final changed = DayPlan.fromRow(plan.toRow())
      ..blocks.singleWhere((b) => b.id == 'a').items.first.status = 'done';
    await t.runAsync(() => db.saveDay(changed));
    await tap(t, find.text('Preview day'));
    await tap(t, find.textContaining('with conflicts'));
    expect(find.textContaining('plan changed'), findsOneWidget);
    expect(find.byType(DayBuilder), findsOneWidget);
    expect(
        (await t.runAsync(db.dayPlans))!.single.blocks.first.items.first.status,
        'done');
  });

  scenario('unavailable items stay visible and can be skipped without a timer',
      (t, db, options) async {
    final plan = makePlan();
    final block = plan.blocks.first;
    block.items.first.ref = 'object:archived';
    await t.runAsync(() async {
      await db.saveTask(
          const PilotTask(id: 'archived', title: 'Archived', archived: true));
      await db.saveDay(plan);
    });
    final fresh = (await t.runAsync(() => PlanChoices.load(db)))!;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      BlockGuidance(db, plan, block, fresh,
          PilotSession(id: 'break', mode: 'break', startedAt: day))
    ]))));
    expect(find.textContaining('On break'), findsOneWidget);
    expect(find.text('Scheduled break'), findsNothing);
    expect(find.textContaining('Unavailable.'), findsOneWidget);
    expect(find.byTooltip('Start activity'), findsOneWidget);
    await tap(t, find.byType(PopupMenuButton<String>).first);
    expect(find.text('Mark complete'), findsNothing);
    await tap(t, find.text('Skip'));
    expect(
        (await t.runAsync(db.dayPlans))!.single.blocks.first.items.first.status,
        'skipped');
    expect((await t.runAsync(db.tracking.currentActivities))!, isEmpty);
  });
}
