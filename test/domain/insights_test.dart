import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/insights.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/review.dart';
import 'package:time_management_system/domain/organization.dart';

DateTime at(int hour, [int day = 1]) => DateTime(2026, 2, day, hour);
const hour = Duration(hours: 1);

PilotLog log(String id, int start, int end,
        {String? task, DateTime? latestStart}) =>
    PilotLog(
        id: id,
        taskId: task,
        title: id,
        start: at(start),
        end: at(end),
        latestStart: latestStart);

LogAssessment assessment(
        PilotLog log, Adherence adherence, List<Contribution> effects,
        {Adherence? override,
        Map<String, Contribution> goalOverrides = const {}}) =>
    LogAssessment(
      logId: log.id,
      fingerprint: log.id,
      createdAt: log.end,
      override: override,
      goalOverrides: goalOverrides,
      segments: [
        ReviewSegment(
            start: log.start,
            end: log.end,
            adherence: adherence,
            reason: '',
            goalEffects: {
              for (var i = 0; i < effects.length; i++) 'goal-$i': effects[i]
            })
      ],
    );

void main() {
  final firstDay = InsightPeriod(at(0), at(0, 2));

  test(
      'independent contribution/adherence and four outcomes preserve uncertainty',
      () {
    final logs = [for (var i = 0; i < 6; i++) log('log$i', i, i + 1)];
    final report = calculateInsights(
        period: firstDay,
        logs: logs,
        tasks: [],
        assessments: [
          assessment(logs[0], Adherence.deviation,
              [Contribution.direct, Contribution.neutral]),
          assessment(logs[1], Adherence.aligned, [Contribution.neutral]),
          assessment(logs[2], Adherence.deviation, [Contribution.neutral]),
          assessment(logs[3], Adherence.aligned, [Contribution.regression]),
          assessment(logs[4], Adherence.aligned,
              [Contribution.direct, Contribution.regression]),
          assessment(logs[5], Adherence.unknown, []),
        ]);
    expect(report.total.elapsed, const Duration(hours: 6));
    expect(report.total.duration(InsightMetric.productive), hour);
    expect(report.total.duration(InsightMetric.neutral), hour);
    expect(report.total.duration(InsightMetric.distracted), hour);
    expect(report.total.duration(InsightMetric.detrimental), hour);
    expect(report.total.duration(InsightMetric.unknownMixed),
        const Duration(hours: 2));
    expect(report.total.duration(InsightMetric.nonproductive),
        const Duration(hours: 3));
    expect(report.total.duration(InsightMetric.unproductive),
        const Duration(hours: 2));
    expect(report.total.contribution[InsightContribution.mixed], hour);
    expect(
        report.total.adherence[Adherence.deviation], const Duration(hours: 2));
  });

  test('elapsed is unioned, conflicting overlaps are mixed, groups may overlap',
      () {
    final logs = [
      log('a', 1, 4, task: 't1'),
      log('b', 2, 5, task: 't2'),
      log('c', 3, 4, task: 't1')
    ];
    const tasks = [
      PilotTask(
          id: 't1', title: 'Work', category: 'A', tags: ['one', 'shared']),
      PilotTask(id: 't2', title: 'Rest', category: 'B', tags: ['shared'])
    ];
    final reviews = [
      assessment(logs[0], Adherence.aligned, [Contribution.direct]),
      assessment(logs[1], Adherence.deviation, [Contribution.neutral]),
      assessment(logs[2], Adherence.aligned, [Contribution.direct])
    ];
    final report = calculateInsights(
        period: firstDay, logs: logs, tasks: tasks, assessments: reviews);
    expect(report.total.elapsed, const Duration(hours: 4));
    expect(report.activityTime, const Duration(hours: 7));
    expect(report.total.duration(InsightMetric.productive), hour);
    expect(report.total.duration(InsightMetric.distracted), hour);
    expect(report.total.duration(InsightMetric.unknownMixed),
        const Duration(hours: 2));
    final category =
        report.series(InsightMetric.elapsed, InsightGrouping.category);
    expect({for (final point in category) point.label: point.value},
        {'A': 3, 'B': 3});
    final tags = report.series(InsightMetric.elapsed, InsightGrouping.tag);
    expect({for (final point in tags) point.label: point.value},
        {'one': 3, 'shared': 4});
    final filtered = calculateInsights(
        period: firstDay,
        logs: logs,
        tasks: tasks,
        assessments: reviews,
        category: 'A');
    expect(filtered.total.elapsed, const Duration(hours: 3));
    expect(filtered.total.duration(InsightMetric.productive),
        const Duration(hours: 3));
  });

  test(
      'missing assessments and gaps remain unknown; exact partial day and uncertainty',
      () {
    final exact = PilotLog(
        id: 'x', title: 'cross midnight', start: at(23), end: at(2, 2));
    final approximate = log('approx', 2, 3, latestStart: at(3));
    final noReview = log('unknown', 4, 5);
    final report =
        calculateInsights(period: InsightPeriod(at(22), at(6, 2)), logs: [
      exact,
      approximate,
      noReview
    ], tasks: [], assessments: [
      LogAssessment(
          logId: exact.id,
          fingerprint: '',
          createdAt: exact.end,
          segments: [
            ReviewSegment(
                start: at(0, 2),
                end: at(1, 2),
                adherence: Adherence.aligned,
                reason: '',
                goalEffects: {'goal': Contribution.direct}),
          ]),
    ]);
    expect(report.approximateEntries, 0); // approximate log is outside range
    expect(report.total.elapsed, const Duration(hours: 3));
    expect(report.total.duration(InsightMetric.unknownMixed),
        const Duration(hours: 2));
    expect(
        report
            .series(InsightMetric.elapsed, InsightGrouping.day)
            .map((p) => p.value),
        [1, 2]);
    final all = calculateInsights(
        period: firstDay,
        logs: [approximate, noReview],
        tasks: [],
        assessments: []);
    expect(all.approximateEntries, 1);
    expect(all.total.duration(InsightMetric.unknownMixed), hour);
  });

  test('review overrides and explicit reusable definition groups', () {
    final value = log('item', 0, 1);
    final report = calculateInsights(
        period: firstDay,
        logs: [value],
        tasks: [],
        assessments: [
          assessment(value, Adherence.deviation, [Contribution.direct],
              override: Adherence.aligned,
              goalOverrides: {'goal-0': Contribution.neutral})
        ],
        definitions: [
          const WorkDefinition(id: 'd', title: 'Read', kind: WorkKind.action)
        ],
        definitionForLog: (_) => 'd');
    expect(report.total.duration(InsightMetric.neutral), hour);
    expect(
        report
            .series(InsightMetric.elapsed, InsightGrouping.entity)
            .single
            .label,
        'Read (action)');
  });

  test(
      'sleep interruption union, waking date, state sample nulls, session overlap',
      () {
    final report = calculateInsights(
        period: InsightPeriod(at(0), at(0, 3)),
        logs: [],
        tasks: [],
        assessments: [],
        sessions: [
          PilotSession(
              id: 'a', mode: 'active', startedAt: at(1), endedAt: at(4)),
          PilotSession(
              id: 'b', mode: 'break', startedAt: at(3), endedAt: at(5)),
          PilotSession(id: 'open', mode: 'active', startedAt: at(6)),
        ],
        samples: [
          StateSample(id: 's', at: at(8), physical: 8)
        ],
        checkIns: [
          PilotCheckIn(
              id: 'c', createdAt: at(9), physicalEnergy: 4, mentalEnergy: 6),
          PilotCheckIn(
              id: 'draft',
              createdAt: at(10),
              physicalEnergy: 0,
              submitted: false),
        ],
        sleepSessions: [
          InsightSleep(bedtime: at(23), wakeAt: at(7, 2), interruptions: [
            InsightSpan(at(1, 2), at(2, 2)),
            InsightSpan(at(1, 2), at(3, 2))
          ]),
          InsightSleep(bedtime: at(21), wakeAt: at(23), canceled: true),
          InsightSleep(bedtime: at(23, 2)),
        ]);
    expect(
        report.sessionDuration(InsightMetric.active), const Duration(hours: 2));
    expect(report.sessionDuration(InsightMetric.breakTime), hour);
    expect(report.sessionOverlap(), hour);
    expect(
        report
            .series(InsightMetric.physical, InsightGrouping.day)
            .map((p) => p.value),
        [6, null]);
    expect(
        report
            .series(InsightMetric.mental, InsightGrouping.day)
            .map((p) => p.value),
        [6, null]);
    expect(
        report
            .series(InsightMetric.sleep, InsightGrouping.day)
            .map((p) => p.value),
        [null, 6]);
  });

  test('CSV protects formulas, delimiters and missing values', () {
    final csv = insightCsv(InsightMetric.mental, [
      const InsightPoint('=SUM(A1)', null, id: 'a,"b"'),
      const InsightPoint('OK', 2.5, count: 2)
    ]);
    expect(csv, contains('"\'=SUM(A1)"'));
    expect(csv, contains('"a,""b"""'));
    expect(csv, contains('rating_0_10,2.5000,2'));
  });

  test(
      'task, action and activity taxonomies inherit ancestors without double counting',
      () {
    const organization = OrganizationSnapshot(categories: [
      CategoryNode(id: 'parent', title: 'Wellness'),
      CategoryNode(id: 'a', title: 'Exercise', parentId: 'parent'),
      CategoryNode(id: 'b', title: 'Preparation', parentId: 'parent'),
    ], tags: [
      TagNode(id: 'root', title: 'Health'),
      TagNode(id: 'p', title: 'Mind', parentIds: ['root']),
      TagNode(id: 'q', title: 'Body', parentIds: ['root']),
      TagNode(id: 'leaf', title: 'Focus', parentIds: ['p', 'q']),
    ], assignments: [
      OrganizationAssignment(
          ref: ObjectRef(OrganizationKind.task, 'task'),
          categoryId: 'a',
          tagIds: ['p']),
      OrganizationAssignment(
          ref: ObjectRef(OrganizationKind.action, 'action'),
          categoryId: 'b',
          tagIds: ['leaf']),
      OrganizationAssignment(
          ref: ObjectRef(OrganizationKind.activity, 'activity'),
          categoryId: 'a',
          tagIds: ['q']),
    ]);
    const tasks = [
      PilotTask(
          id: 'task', title: 'Workout', category: 'Exercise', tags: ['Mind']),
      PilotTask(
          id: 'inline', title: 'Errand', category: 'Errands', tags: ['Travel'])
    ];
    const definitions = [
      WorkDefinition(id: 'action', title: 'Warm up', kind: WorkKind.action),
      WorkDefinition(id: 'activity', title: 'Workout', kind: WorkKind.activity)
    ];
    final logs = [
      PilotLog(
          id: 'action-log',
          title: 'Warm up',
          taskId: 'task',
          definitionId: 'action',
          start: at(1),
          end: at(3)),
      PilotLog(
          id: 'activity-log',
          title: 'Workout',
          definitionId: 'activity',
          start: at(2),
          end: at(4)),
      log('inline-log', 4, 5, task: 'inline'),
    ];
    final report = calculateInsights(
        period: firstDay,
        logs: logs,
        tasks: tasks,
        assessments: [],
        definitions: definitions,
        organization: organization);
    expect(report.total.elapsed, const Duration(hours: 4));
    final categories = {
      for (final point
          in report.series(InsightMetric.elapsed, InsightGrouping.category))
        point.id: point.value
    };
    expect(categories, {
      'category:parent': 3,
      'category:a': 3,
      'category:b': 2,
      'inline:Errands': 1
    });
    final tags = {
      for (final point
          in report.series(InsightMetric.elapsed, InsightGrouping.tag))
        point.id: point.value
    };
    expect(tags, {
      'tag:root': 3,
      'tag:p': 2,
      'tag:q': 3,
      'tag:leaf': 2,
      'inline-tag:Travel': 1
    });
    final options = insightCategoryOptions(tasks, organization);
    expect(
        options.map((option) => option.id),
        containsAll(
            ['category:parent', 'category:a', 'category:b', 'inline:Errands']));
    expect(
        options.map((option) => option.id), isNot(contains('inline:Exercise')));
    final filtered = calculateInsights(
        period: firstDay,
        logs: logs,
        tasks: tasks,
        assessments: [],
        definitions: definitions,
        organization: organization,
        category: 'category:parent');
    expect(filtered.total.elapsed, const Duration(hours: 3));
    final inline = calculateInsights(
        period: firstDay,
        logs: logs,
        tasks: tasks,
        assessments: [],
        definitions: definitions,
        organization: organization,
        category: 'inline:Errands');
    expect(inline.total.elapsed, hour);
  });

  test(
      'comparison CSV retains both metrics and applies category only to log series',
      () {
    final csv =
        insightCsv(InsightMetric.elapsed, [const InsightPoint('Day', 1)],
            category: 'Work',
            additionalSeries: {
              InsightMetric.breakTime: [const InsightPoint('Day', 2)]
            });
    expect(csv, contains('elapsed,hours,1.0000,,,"Work"'));
    expect(csv, contains('breakTime,hours,2.0000,,,""'));
    expect(csv.split('\r\n'), hasLength(3));
  });
}
