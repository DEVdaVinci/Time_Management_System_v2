import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/organization.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/tracking.dart';

void main() {
  late SQLitePilotStore store;
  final day = DateTime(2026, 12, 18);
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    store = await SQLitePilotStore.open(path: inMemoryDatabasePath);
  });
  tearDown(() async {
    await store.close();
  });

  test('progress and editor writes fail atomically on a stale day', () async {
    final draft = DayPlan('day:2026-12-18', 'Study', day,
        [DayBlock(id: 'study', name: 'Study', minute: 480)]);
    await store.saveDay(draft, createOnly: true);
    await expectLater(store.saveDay(draft, createOnly: true), throwsStateError);
    final editor = (await store.dayPlans()).single;
    draft.blocks.single.name = 'Newer version';
    await store.saveDay(draft, expected: editor);
    final timer =
        CurrentActivity(id: 'timer', title: 'Reading', startedAt: day);
    await store.tracking.startActivities([timer]);
    final next = CurrentActivity(
        id: 'next',
        title: 'Test',
        startedAt: day.add(const Duration(minutes: 20)));
    final stale = DayPlan.fromRow(editor.toRow());
    stale.blocks.single.name = 'Stale editor';
    await expectLater(
        store.tracking.startActivities([next],
            endIds: {'timer'},
            saveProgress: (db) =>
                store.persistDay(db, stale, expected: editor)),
        throwsStateError);
    await expectLater(store.saveDay(stale, expected: editor), throwsStateError);
    expect((await store.dayPlans()).single.blocks.single.name, 'Newer version');
    expect((await store.tracking.currentActivities()).single.id, 'timer');
    expect(await store.logs(), isEmpty);
  });

  for (final kind in ['task', 'activity', 'action']) {
    test(
        'classification to $kind keeps custom titles, old plans and assignment metadata',
        () async {
      await store.saveShared('ride', 'Drive', 'undefined', WorkRule.automatic);
      await store.organization
          .saveCategory(const CategoryNode(id: 'travel', title: 'Travel'));
      await store.organization
          .saveTag(const TagNode(id: 'pickup', title: 'Pickup'));
      const before = ObjectRef(OrganizationKind.activity, 'ride');
      await store.organization.saveAssignment(const OrganizationAssignment(
          ref: before, categoryId: 'travel', tagIds: ['pickup']));
      await store.planning.saveFocusList(FocusList(
          id: 'shift',
          title: 'Shift',
          start: day,
          end: day.add(const Duration(days: 1)),
          items: const [
            FocusRule(kind: FocusKind.activity, ref: 'ride', include: false)
          ]));
      await store.saveDay(DayPlan('day:2026-12-18', 'Study', day, [
        DayBlock(id: 'drive', name: 'Commute', minute: 480, groups: [
          PlanGroup(items: [PlanItem('object:ride')])
        ])
      ]));
      await store.saveLog(PilotLog(
          id: 'history',
          definitionId: 'ride',
          title: 'Drive to pick up groceries',
          notes: 'Cold',
          start: day,
          end: day.add(const Duration(minutes: 15))));
      await store.tracking.startActivities([
        CurrentActivity(
            id: 'timer',
            title: 'Drive',
            definitionId: 'ride',
            notes: 'Traffic',
            startedAt: day)
      ]);
      await store.backup.restoreJson(await store.backup.exportJson());
      await store.saveShared('ride', 'Drive home', kind, WorkRule.exclude);
      final after = ObjectRef(OrganizationKind.values.byName(kind), 'ride');
      final links = await store.organization.snapshot();
      expect(links.assignments.single.ref, after);
      expect(links.assignedCategory(after)?.title, 'Travel');
      expect(links.assignedTags(after).single.id, 'pickup');
      final rule = (await store.planning.focusLists()).single.items.single;
      expect(rule.ref, 'ride');
      expect(rule.include, isFalse);
      expect(rule.kind.name, kind);
      if (kind == 'task') {
        final task = (await store.tasks()).single;
        expect(task.category, 'Travel');
        expect(task.tags, ['Pickup']);
        await store.saveTask(PilotTask(
            id: 'ride',
            title: 'Drive back',
            category: task.category,
            tags: task.tags));
      } else {
        await store.planning.saveDefinition(WorkDefinition(
            id: 'ride',
            title: 'Drive back',
            kind: WorkKind.values.byName(kind),
            standalone: kind == 'activity'));
      }
      await store.backup.restoreJson(await store.backup.exportJson());
      expect((await store.tracking.currentActivities()).single.title,
          'Drive back');
      expect(
          (await store.tracking.currentActivities()).single.notes, 'Traffic');
      final log = (await store.logs()).single;
      expect(log.title, 'Drive to pick up groceries');
      expect(log.taskId ?? log.definitionId, 'ride');
      expect(log.notes, 'Cold');
      expect(
          (await store.dayPlans()).single.blocks.single.items.single.selected,
          'ride');
      expect((await store.workIndex()).counts('ride'), isFalse);
    });
  }
  test(
      'regular definition editing keeps the provisional category and exclusions',
      () async {
    await store.saveShared('walk', 'Walking', 'undefined', WorkRule.automatic);
    const draft = ObjectRef(OrganizationKind.activity, 'walk');
    await store.organization
        .saveCategory(const CategoryNode(id: 'move', title: 'Movement'));
    await store.organization.saveAssignment(
        const OrganizationAssignment(ref: draft, categoryId: 'move'));
    await store.planning.saveFocusList(FocusList(
        id: 'away',
        title: 'Out',
        start: day,
        end: day.add(const Duration(days: 1)),
        items: const [
          FocusRule(kind: FocusKind.activity, ref: 'walk', include: false)
        ]));
    await store.planning.saveDefinition(const WorkDefinition(
        id: 'walk', title: 'Walk to store', kind: WorkKind.action));
    expect(
        (await store.organization.snapshot())
            .assignedCategory(const ObjectRef(OrganizationKind.action, 'walk'))
            ?.id,
        'move');
    expect((await store.planning.focusLists()).single.items.single.kind,
        FocusKind.action);
    expect((await store.planning.focusLists()).single.items.single.include,
        isFalse);
  });

  test('a stale definition editor cannot recreate the task as a second object',
      () async {
    await store.saveShared('ride', 'Drive', 'undefined', WorkRule.automatic);
    final draft = (await store.planning.definitions()).single;
    await store.saveShared('ride', 'Drive', 'task', WorkRule.automatic);
    await expectLater(store.planning.saveDefinition(draft), throwsStateError);
    expect((await store.tasks()).single.id, 'ride');
    expect(await store.planning.definitions(), isEmpty);
  });
  test(
      'regular planning and shared name edits keep current routine steps and historical task snapshots',
      () async {
    await store.saveShared('trip', 'Trip', 'undefined', WorkRule.automatic);
    await store.saveShared(
        'trip', 'Food pickup', 'activity', WorkRule.automatic);
    await store.saveShared('drive', 'Drive', 'action', WorkRule.automatic);
    await store.saveShared('collect', 'Collect', 'action', WorkRule.automatic);
    const def = WorkDefinition(
        id: 'trip',
        title: 'Pickup food',
        kind: WorkKind.activity,
        components: [
          WorkComponent(childId: 'drive'),
          WorkComponent(childId: 'collect', required: false)
        ]);
    await store.planning.saveDefinition(def);
    final snapshot =
        WorkGraph(await store.planning.definitions()).snapshotSteps(['trip']);
    final recorded = [
      for (final step in snapshot)
        PilotStep(
            id: step.id,
            sourceId: step.sourceId,
            parentId: step.parentId,
            title: step.title,
            required: step.required,
            completed: step.sourceId == 'drive')
    ];
    await store
        .saveTask(PilotTask(id: 'first', title: 'Earlier', steps: recorded));
    await store.saveShared('trip', 'Food run', 'activity', WorkRule.automatic);
    await store.saveShared(
        'drive', 'Drive there', 'action', WorkRule.automatic);
    final current =
        WorkGraph(await store.planning.definitions()).snapshotSteps(['trip']);
    expect(current.map((s) => s.title), ['Food run', 'Drive there', 'Collect']);
    expect(current.last.required, isFalse);
    expect(current.every((s) => !s.completed), isTrue);
    Future<void> verifyHistory() async {
      final past = (await store.tasks()).single.steps;
      expect(past.map((s) => s.id), recorded.map((s) => s.id));
      expect(past.map((s) => s.parentId),
          [null, recorded.first.id, recorded.first.id]);
      expect(past.map((s) => s.title), ['Pickup food', 'Drive', 'Collect']);
      expect(past.map((s) => s.sourceId), ['trip', 'drive', 'collect']);
      expect(past.map((s) => s.required), [true, true, false]);
      expect(past.map((s) => s.completed), [false, true, false]);
    }

    await verifyHistory();
    await store.backup.restoreJson(await store.backup.exportJson());
    await verifyHistory();
  });
}
