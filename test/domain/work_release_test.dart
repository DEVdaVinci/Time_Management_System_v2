import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/ui/pilot_home.dart';
import 'package:time_management_system/ui/review_home.dart';
import 'package:time_management_system/ui/insights_home.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/organization.dart';
import 'package:time_management_system/domain/insights.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/review.dart';

void main() {
  final day = DateTime(2026, 12, 20);
  DateTime at(int minute) => day.add(Duration(minutes: minute));
  const tasks = [
    PilotTask(id: 'project', title: 'Study', category: 'Study', steps: [
      PilotStep(id: 'read', title: 'Chapter', sourceId: 'routine'),
    ]),
    PilotTask(id: 'rest', title: 'Stretch', category: 'Rest'),
    PilotTask(id: 'unclassified', title: 'Work', category: 'Work'),
  ];
  const goals = [
    Goal(id: 'graduate', title: 'Graduate', taskIds: ['project'])
  ];
  const definitions = [
    WorkDefinition(
        id: 'routine',
        title: 'Routine',
        kind: WorkKind.activity,
        components: [
          WorkComponent(childId: 'open'),
          WorkComponent(childId: 'read'),
        ]),
    WorkDefinition(id: 'open', title: 'Find book', kind: WorkKind.action),
    WorkDefinition(id: 'read', title: 'Read', kind: WorkKind.action),
  ];
  final work = WorkIndex(tasks, definitions, goals,
      const {'open': WorkRule.exclude, 'rest': WorkRule.include});
  PilotLog log(String id, int start, int end,
          {String? task,
          String? definition,
          String mode = 'active',
          DateTime? latestStart,
          DateTime? latestEnd}) =>
      PilotLog(
          id: id,
          title: 'A custom occurrence',
          start: at(start),
          end: at(end),
          taskId: task,
          definitionId: definition,
          context: mode,
          latestStart: latestStart,
          latestEnd: latestEnd);
  final period = InsightPeriod(day, DateTime(2026, 12, 21));
  final selected = [
    log('before', -45, 30, task: 'project'),
    log('same', 10, 45, task: 'project'),
    log('related', 20, 55, definition: 'read'),
    log('manual', 35, 65, task: 'rest', mode: 'break'),
    log('other', 55, 85, task: 'unclassified'),
    log('excluded', 75, 90, definition: 'open'),
    log('uncertain', 85, 125, task: 'project', latestStart: at(95)),
    log('outside', -60, 0, task: 'project'),
    log('midnight', 1430, 1450, task: 'project')
  ];
  List<ReviewSegment> assess(PilotLog entry, List<PilotBlock> blocks,
          {List<FocusList> focus = const []}) =>
      assessLog(entry,
          blocks: blocks,
          tasks: tasks,
          definitions: definitions,
          goals: goals,
          focusLists: focus,
          settings: const ReviewSettings());
  PilotBlock block(
          {String label = 'Work',
          List<String> ids = const [],
          List<String> categories = const []}) =>
      PilotBlock(
          id: 'plan:first',
          taskId: 'plan:block',
          start: day,
          end: at(120),
          contextLabel: label,
          allowedTaskIds: ids,
          allowedCategories: categories);
  InsightReport report(List<PilotLog> logs,
          {String? category, List<LogAssessment> assessments = const []}) =>
      calculateInsights(
          period: period,
          logs: logs,
          tasks: tasks,
          definitions: definitions,
          assessments: assessments,
          category: category,
          workIndex: work);

  test(
      'goal path reaches a nested action, and explicit rules win independently of labels',
      () {
    expect(work.explain('read'), contains('Graduate'));
    expect(work.explain('read'), contains('Routine'));
    expect(work.counts('read'), isTrue);
    expect(work.counts('open'), isFalse);
    expect(work.counts('rest'), isTrue);
    expect(work.counts('unclassified'), isNull);
    expect(work.counts(null), isNull);
  });
  test(
      'daily Work coverage clips to midnight and excludes uncertain time, overlaps once across views',
      () {
    final totals = reviewTotals(period.start, period.end, selected, [], tasks,
        workIndex: work);
    final results = report(selected);
    expect(work.total(selected, period.start, period.end),
        const Duration(minutes: 75));
    expect(totals.work, const Duration(minutes: 75));
    expect(results.total.work, totals.work);
    expect(results.total.elapsed, const Duration(minutes: 100));
    expect(results.total.unclassified, const Duration(minutes: 20));
    expect(results.approximateEntries, 1);
    expect(results.activityTime, totals.activityTime);
    expect(results.total.adherence, totals.byAdherence);
    expect(results.series(InsightMetric.work, InsightGrouping.day).single.value,
        1.25);
    expect(report(selected, category: 'Study').total.work,
        const Duration(minutes: 55));
    expect(report(selected, category: 'Rest').total.work,
        const Duration(minutes: 30));
    expect(report(selected, category: 'Work').total.work, Duration.zero);
  });
  test(
      'Work counts a deviation and ignores adherence corrections and block labels',
      () {
    final entries = [
      log('unplanned', 0, 45, task: 'project'),
      log('planned', 30, 90, task: 'unclassified')
    ];
    final blocks = [
      block(ids: ['unclassified'])
    ];
    List<LogAssessment> assessments({Adherence? override}) => [
          for (final e in entries)
            LogAssessment(
                logId: e.id,
                fingerprint: e.id,
                createdAt: day,
                segments: assess(e, blocks),
                override: override)
        ];
    final review = reviewTotals(day, period.end, entries, assessments(), tasks,
        workIndex: work);
    final summary = report(entries, assessments: assessments());
    expect(summary.total.adherence, review.byAdherence);
    expect(summary.total.adherence[Adherence.deviation],
        const Duration(minutes: 30));
    expect(
        summary.total.adherence[Adherence.mixed], const Duration(minutes: 15));
    expect(summary.total.adherence[Adherence.aligned],
        const Duration(minutes: 45));
    expect(review.work, const Duration(minutes: 45));
    expect(summary.total.work, review.work);
    final revised =
        report(entries, assessments: assessments(override: Adherence.aligned));
    expect(revised.total.adherence[Adherence.aligned],
        const Duration(minutes: 90));
    expect(revised.total.work, review.work);
  });
  test(
      'a selected item and an alternative definition are evaluated using identity',
      () {
    final read = log('s', 0, 10, definition: 'read');
    final open = log('o', 0, 10, definition: 'open');
    final allowed = block(label: 'Break', ids: ['read']);
    expect(assess(read, [allowed]).single.adherence, Adherence.aligned);
    expect(assess(open, [allowed]).single.adherence, Adherence.deviation);
    expect(
        assess(open, [
          block(categories: ['activity:routine'])
        ]).single.adherence,
        Adherence.aligned);
    expect(
        assess(log('study', 0, 10, task: 'project'), [
          block(categories: ['*'])
        ]).single.adherence,
        Adherence.aligned);
    expect(
        assess(read, [
          block(categories: ['*'])
        ]).single.adherence,
        Adherence.deviation);
    expect(assess(log('unlinked', 0, 10), [allowed]).single.adherence,
        Adherence.unknown);
  });
  test('time-limited focus list is resolved only while its rules are active',
      () {
    final focus = FocusList(
        id: 'f',
        title: 'Study',
        start: at(5),
        end: at(15),
        items: const [FocusRule(kind: FocusKind.task, ref: 'project')]);
    final logEntry = log('a', 0, 20, task: 'project');
    final segments = assess(logEntry, [
      block(categories: ['focus:f'])
    ], focus: [
      focus
    ]);
    expect(segments.map((s) => s.adherence),
        [Adherence.deviation, Adherence.aligned, Adherence.deviation]);
    expect(
        assess(log('b', 0, 20, task: 'rest'), [
          block(categories: ['focus:f'])
        ], focus: [
          focus
        ]).every((s) => s.adherence == Adherence.deviation),
        isTrue);
  });

  test('zero-width uncertainty is exact on both sides of midnight', () {
    final entry = log('bounds', 1430, 1460,
        task: 'project', latestStart: at(1430), latestEnd: at(1460));
    final secondDay =
        InsightPeriod(period.end, DateTime(day.year, day.month, day.day + 2));
    for (final p in [period, secondDay]) {
      final review =
          reviewTotals(p.start, p.end, [entry], [], tasks, workIndex: work);
      final result = calculateInsights(
          period: p,
          logs: [entry],
          tasks: tasks,
          assessments: [],
          workIndex: work);
      final minutes = p == period ? 10 : 20;
      expect(result.total.work, Duration(minutes: minutes));
      expect(review.work, result.total.work);
      expect(review.activityTime, review.work);
      expect(review.approximateEntries, 0);
      expect(result.approximateEntries, 0);
    }
  });

  test('copied choices shift adherence without changing Work eligibility', () {
    final item = PlanItem('activity:routine');
    final plan = DayPlan('day', 'Evening', day, [
      DayBlock(id: 'r', name: 'Read', minute: 0, groups: [
        PlanGroup(items: [item])
      ])
    ]);
    final read = log('a', 0, 10, definition: 'read');
    final open = log('b', 0, 10, definition: 'open');
    final draft = DayPlan('next', 'Evening', day, plan.copyBlocks());
    item.choice = 'open';
    expect(assess(read, plan.schedule()).single.adherence, Adherence.deviation);
    expect(assess(open, plan.schedule()).single.adherence, Adherence.aligned);
    expect(assess(read, draft.schedule()).single.adherence, Adherence.aligned);
    expect(assess(open, draft.schedule()).single.adherence, Adherence.aligned);
    expect(work.total([open], day, period.end), Duration.zero);
    expect(work.total([read], day, period.end), const Duration(minutes: 10));
  });

  test('a parent category accepts a linked definition in a nested category',
      () {
    const organization = OrganizationSnapshot(categories: [
      CategoryNode(id: 'c', title: 'Skills'),
      CategoryNode(id: 'reading', title: 'Reading', parentId: 'c')
    ], assignments: [
      OrganizationAssignment(
          ref: ObjectRef(OrganizationKind.action, 'read'),
          categoryId: 'reading')
    ]);
    List<ReviewSegment> result(String id) =>
        assessLog(log('l', 0, 5, definition: id),
            blocks: [
              block(categories: ['Skills'])
            ],
            tasks: tasks,
            goals: goals,
            definitions: definitions,
            focusLists: [],
            settings: const ReviewSettings(),
            organization: organization);
    expect(result('read').single.adherence, Adherence.aligned);
    expect(result('open').single.adherence, Adherence.deviation);
  });
  test(
      'reviewed rows follow shared changes while real corrections are reviewed again',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final db = await SQLitePilotStore.open(path: inMemoryDatabasePath);
    try {
      await db.saveShared('obj', 'New idea', 'undefined', WorkRule.automatic);
      await db.saveLog(PilotLog(
          id: 'entry',
          title: 'New idea',
          definitionId: 'obj',
          start: at(10),
          end: at(20)));
      Future<LogAssessment> refresh() async => (await db.review
              .refreshAssessments(db, db.planning, logIds: {'entry'}))
          .single;
      final first = await refresh();
      await db.review.markReviewed(first,
          override: Adherence.aligned, reason: 'Reviewed within the plan');
      await db.saveShared('obj', 'Outline', 'undefined', WorkRule.include);
      final renamed = await refresh();
      expect(renamed.reviewed, isTrue);
      expect(renamed.override, Adherence.aligned);
      await db.saveShared('obj', 'Outline', 'task', WorkRule.include);
      final after = await refresh();
      expect(after.reviewed, isTrue);
      expect(after.override, Adherence.aligned);
      expect(after.reason, 'Reviewed within the plan');
      expect(stamp(after.createdAt), stamp(first.createdAt));
      expect(after.fingerprint, isNot(first.fingerprint));
      await db.backup.restoreJson(await db.backup.exportJson());
      expect((await refresh()).reviewed, isTrue);
      await db.saveLog(PilotLog(
          id: 'entry',
          title: 'Outline',
          taskId: 'obj',
          start: at(9),
          end: at(20)));
      final correction = await refresh();
      expect(correction.reviewed, isFalse);
      expect(correction.override, isNull);
    } finally {
      await db.close();
    }
  });

  testWidgets(
      'Correcting routine adherence preserves Work in Review, Today and Insights',
      (tester) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final db = (await tester.runAsync(() async {
      final store = await SQLitePilotStore.open(path: inMemoryDatabasePath);
      for (final def in definitions.reversed) {
        await store.planning.saveDefinition(def);
      }
      await store.saveShared(
          'routine', 'Routine', 'activity', WorkRule.include);
      await store.saveShared('open', 'Find book', 'action', WorkRule.exclude);
      await store.saveLog(PilotLog(
          id: 'first',
          title: 'Before breakfast',
          definitionId: 'routine',
          performedSteps: const ['Collected a reserved book'],
          start: today,
          end: today.add(const Duration(minutes: 45))));
      await store.saveLog(PilotLog(
          id: 'second',
          title: 'After breakfast',
          definitionId: 'routine',
          start: today.add(const Duration(minutes: 20)),
          end: today.add(const Duration(hours: 1))));
      await store.saveLog(PilotLog(
          id: 'third',
          title: 'Find book',
          definitionId: 'open',
          start: today.add(const Duration(hours: 1)),
          end: today.add(const Duration(hours: 2))));
      return store;
    }))!;
    Future<void> waitFor(Finder finder) async {
      for (int i = 0; i < 48 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump(const Duration(milliseconds: 90));
      }
      expect(finder, findsWidgets);
    }

    await tester.binding.setSurfaceSize(const Size(375, 812));
    try {
      await tester.pumpWidget(MaterialApp(
          home:
              ReviewHome(store: db.review, pilot: db, planning: db.planning)));
      await waitFor(find.text('Work · calendar day: 1h 0m'));
      await tester.scrollUntilVisible(
          find.text('Before breakfast · Routine').last, 230);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Before breakfast · Routine').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Before breakfast · Routine').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Usual steps'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Steps performed'));
      await tester.pumpAndSettle();
      expect(find.text('Collected a reserved book'), findsOneWidget);
      await tester.tap(find.text('Steps performed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Usual steps'));
      await tester.pumpAndSettle();
      expect(find.text('Find book'), findsWidgets);
      expect(find.text('Read'), findsOneWidget);
      final dropdown = find.byType(DropdownButtonFormField<Adherence?>);
      await tester.ensureVisible(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('aligned').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Followed my plan');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await waitFor(find.textContaining('\naligned'));
      await tester.pumpAndSettle();

      // The first 20 minutes are aligned. The next 25 overlap an unknown log.
      expect(find.text('Work · calendar day: 1h 0m'), findsOneWidget);
      final aligned = find.ancestor(
          of: find.text('aligned'), matching: find.byType(ListTile));
      expect(find.descendant(of: aligned, matching: find.text('0h 20m')),
          findsOneWidget);
      await tester.tap(find.text('Before breakfast · Routine').last);
      await tester.pumpAndSettle();
      expect(find.text('Saved adherence: aligned'), findsOneWidget);
      expect(find.text('Original assessment'), findsOneWidget);
      expect(find.textContaining('· unknown'), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(420, 1000));
      await tester.pumpWidget(MaterialApp(
          home: PilotHome(
              store: db, planning: db.planning, tracking: db.tracking)));
      await waitFor(find.text('Work since midnight'));
      final minutes = DateTime.now().difference(today).inMinutes;
      final summary = find.ancestor(
          of: find.text('Work since midnight'),
          matching: find.byType(ListTile));
      final workMinutes = minutes.clamp(0, 60);
      expect(
          find.descendant(
              of: summary,
              matching:
                  find.text('${workMinutes ~/ 60}h ${workMinutes % 60}m')),
          findsOneWidget);
      expect(
          find.textContaining(
              'Schedule adherence · 0h ${minutes.clamp(0, 20)}m aligned'),
          findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(
          home: InsightsHome(
              store: db.review, pilot: db, planning: db.planning)));
      await waitFor(find.text('Activity outcomes'));
      await tester.scrollUntilVisible(find.text('Work time'), 200);
      await tester.pumpAndSettle();
      final tile = find.ancestor(
          of: find.text('Work time'), matching: find.byType(ExpansionTile));
      expect(find.descendant(of: tile, matching: find.text('1h 0m')),
          findsOneWidget);
      expect(find.text('Schedule adherence'), findsOneWidget);
      final alignedRow = find
          .ancestor(of: find.text('Aligned'), matching: find.byType(Row))
          .first;
      expect(find.descendant(of: alignedRow, matching: find.text('0h 20m')),
          findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(db.close);
      await tester.binding.setSurfaceSize(null);
    }
  });
}
