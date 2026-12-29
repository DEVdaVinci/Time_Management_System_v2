import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';

void main() {
  final day = DateTime(2026, 3, 17);
  DateTime at(int minutes) => day.add(Duration(minutes: minutes));

  group('Goal-based Work', () {
    const note = WorkDefinition(
        id: 'idea', title: 'Capture idea', kind: WorkKind.undefined);
    const walk =
        WorkDefinition(id: 'walk', title: 'Walk', kind: WorkKind.action);
    const ride =
        WorkDefinition(id: 'ride', title: 'Ride', kind: WorkKind.action);
    const drive =
        WorkDefinition(id: 'drive', title: 'Drive', kind: WorkKind.action);
    const slot = WorkDefinition(
        id: 'transport',
        title: 'Transport',
        kind: WorkKind.action,
        alternatives: ['ride', 'drive']);
    const errand = WorkDefinition(
        id: 'errand',
        title: 'Errand',
        kind: WorkKind.activity,
        components: [
          WorkComponent(childId: 'walk'),
          WorkComponent(childId: 'transport')
        ]);
    const course = Goal(id: 'course', title: 'Graduate');
    const classGoal = Goal(id: 'week', title: 'Study strategy', parentIds: [
      'course'
    ], taskIds: [
      'study'
    ], criteria: [
      GoalCriterion(id: 'first', title: 'Attend lecture', taskIds: ['study'])
    ]);
    final definitions = [note, walk, ride, drive, slot, errand];
    final steps = WorkGraph(definitions)
        .snapshotSteps(['errand'], selections: {'transport': 'ride'});
    final study = PilotTask(id: 'study', title: 'Get to class', steps: steps);

    test(
        'explanation follows parent, criterion, task and actual selected prerequisite',
        () {
      final index = WorkIndex([study], definitions, [classGoal, course], {});
      expect(index.counts('study'), isTrue);
      expect(index.counts('ride'), isTrue);
      expect(index.counts('walk'), isTrue);
      expect(index.counts('drive'), isNull);
      expect(
          index.explain('ride'),
          contains(
              'Graduate via Study strategy via Attend lecture via Get to class'));
      expect(index.counts('idea'), isNull);
      expect(index.counts(null), isNull);
    });
    test('object overrides take precedence over automatic and reset cleanly',
        () {
      final rules = {'study': WorkRule.exclude, 'idea': WorkRule.include};
      final index = WorkIndex([study], definitions, [classGoal, course], rules);
      expect(index.counts('study'), isFalse);
      expect(index.counts('idea'), isTrue);
      expect(index.counts('ride'), isTrue);
      expect(index.explain('study'), contains('by you'));
      final reset = WorkIndex(
          [study],
          definitions,
          [classGoal, course],
          {
            'study': WorkRule.automatic,
            'idea': WorkRule.automatic,
          });
      expect(reset.counts('idea'), isNull);
      expect(reset.counts('study'), isTrue);
    });
    test(
        'exact times form a clipped union, with no classification from mode or title',
        () {
      final index = WorkIndex([study], definitions, [classGoal, course], {});
      PilotLog log(int start, int end,
              {String? task = 'study',
              String? source,
              int? lastStart,
              int? lastEnd,
              String mode = 'active'}) =>
          PilotLog(
              id: '$start-$end',
              title: 'Work',
              start: at(start),
              end: at(end),
              taskId: task,
              definitionId: source,
              latestStart: lastStart == null ? null : at(lastStart),
              latestEnd: lastEnd == null ? null : at(lastEnd),
              context: mode);
      final logs = [
        log(5, 30),
        log(7, 13),
        log(20, 45, task: null, source: 'ride'),
        log(45, 50, lastStart: 45, lastEnd: 50),
        log(40, 59, lastEnd: 62),
        log(42, 65, lastStart: 51),
        log(52, 64, task: null),
        log(50, 61, task: 'other'),
        log(65, 100, mode: 'break'),
        log(90, 110)
      ];
      expect(index.total(logs.reversed, at(10), at(90)),
          const Duration(minutes: 65));
      expect(index.total(logs, at(50), at(65)), Duration.zero);
      expect(index.total(logs, at(0), at(5)), Duration.zero);
      expect(index.total(logs, at(26), at(26)), Duration.zero);
    });
    test(
        'an undefined log can be focused before classification, then scheduled once typed',
        () {
      final graph = WorkGraph([note]);
      graph.validate();
      final focus = resolveFocus(
          day,
          [
            FocusList(
                id: 'list',
                title: 'Today',
                start: day,
                end: at(90),
                items: const [FocusRule(kind: FocusKind.activity, ref: 'idea')])
          ],
          GoalGraph([], []),
          graph);
      expect(focus.included, contains('activity:idea'));
      expect(focus.included, isNot(contains('undefined:idea')));
      expect(() => graph.snapshotSteps(['idea']), throwsArgumentError);
      const standalone = WorkDefinition(
          id: 'idea',
          title: 'Capture idea',
          kind: WorkKind.activity,
          standalone: true);
      final result = WorkGraph([standalone]).snapshotSteps(['idea']);
      expect(result.single.sourceId, 'idea');
      expect(result.single.title, note.title);
    });
    test(
        'an activity with components still requires two distinct resolved actions',
        () {
      expect(
          () => WorkGraph(definitions)
              .snapshotSteps(['errand'], selections: {'transport': 'drive'}),
          returnsNormally);
      const collapsed = WorkDefinition(
          id: 'pair',
          title: 'Pair',
          kind: WorkKind.activity,
          standalone: true,
          components: [
            WorkComponent(childId: 'ride'),
            WorkComponent(childId: 'transport')
          ]);
      expect(
          () => WorkGraph([ride, drive, slot, collapsed])
              .snapshotSteps(['pair'], selections: {'transport': 'ride'}),
          throwsArgumentError);
    });
  });

  group('Schedule rules', () {
    DayBlock block(String id,
            {int minute = 540,
            int minutes = 30,
            int window = 0,
            String? after,
            int offset = 0,
            List<PlanGroup>? groups}) =>
        DayBlock(
            id: id,
            name: id,
            minute: minute,
            minutes: minutes,
            window: window,
            after: after,
            offset: offset,
            groups: groups);
    DayPlan plan(List<DayBlock> blocks) => DayPlan('plan', 'Day', day, blocks);
    test('required steps gate later groups and optional choices can be skipped',
        () {
      final optional = PlanItem('object:water', required: false);
      final first = PlanItem('object:prepare');
      final next = PlanItem('category:Exercise');
      final choice = PlanItem('focus:food');
      final last = PlanItem('object:review');
      final routine = block('routine', groups: [
        PlanGroup(items: [optional, first]),
        PlanGroup(ordered: false, items: [next, choice]),
        PlanGroup(items: [last])
      ]);
      expect(routine.available, [optional, first]);
      optional.status = 'skipped';
      expect(routine.available, [first]);
      first.status = 'done';
      expect(routine.available, [next, choice]);
      choice.choice = 'breakfast';
      choice.status = 'done';
      expect(routine.available, [next]);
      next.status = 'skipped';
      expect(routine.available, [last]);
    });
    test(
        'flexibility propagates through prior ends but stops at a clock anchor',
        () {
      final entries = plan([
        block('open', minute: 1395, window: 15),
        block('move', after: 'open', offset: 20, window: 10),
        block('read', after: 'move'),
        block('fixed', minute: 480)
      ]).schedule();
      expect(entries[0].latestStart, at(1410));
      expect(entries[1].start, at(1445));
      expect(entries[1].latestStart, at(1470));
      expect(entries[2].start, at(1475));
      expect(entries[2].latestEnd, at(1530));
      expect(entries[3].start, at(480));
      expect(entries[3].latestEnd, isNull);
    });
    test(
        'template instances reset progress and retain independent anchors and item identities',
        () {
      final source = DayPlan('template', 'Study', null, [
        block('a', groups: [
          PlanGroup(items: [
            PlanItem('object:book', status: 'done'),
            PlanItem('focus:ideas', choice: 'article', status: 'done')
          ])
        ]),
        block('b', after: 'a', offset: 5),
      ]);
      final copied = plan(source.copyBlocks());
      final other = plan(source.copyBlocks());
      expect(copied.blocks.last.after, copied.blocks.first.id);
      expect(copied.blocks.first.id, isNot(other.blocks.first.id));
      expect(copied.blocks.first.items.first.selected, 'book');
      expect(copied.blocks.first.items.last.selected, isNull);
      expect(copied.blocks.first.items.every((e) => e.pending), isTrue);
      copied.blocks.first.items.last.choice = 'draft';
      copied.blocks.first.minutes = 80;
      expect(copied.schedule().last.start, at(625));
      expect(other.schedule().last.start, at(575));
      expect(source.blocks.first.items.last.choice, 'article');
      expect(source.blocks.first.items.first.status, 'done');
    });
    test(
        'preview preserves eligibility until the selected object replaces its permission',
        () {
      final pool = PlanItem('category:*');
      final p = plan([
        block('zoom', groups: [
          PlanGroup(items: [
            pool,
            PlanItem('focus:today'),
            PlanItem('activity:prep'),
            PlanItem('category:Read'),
            PlanItem('object:one')
          ])
        ])
      ]);
      final before = p.schedule().single;
      expect(before.allowedCategories,
          unorderedEquals(['*', 'focus:today', 'activity:prep', 'Read']));
      expect(before.allowedTaskIds, ['one']);
      pool.choice = 'other';
      final after = p.schedule().single;
      expect(after.allowedCategories, isNot(contains('*')));
      expect(after.allowedTaskIds, ['other', 'one']);
      expect(before.allowedTaskIds, ['one']);
    });
    test('unusable anchors and malformed minutes fail before writing a day',
        () {
      for (final invalid in [
        [block('cycle', after: 'cycle')],
        [block('a'), block('b', after: 'a', offset: 147000000000)],
        [block('a'), block('a')],
        [block('a', window: 1430)],
        [block('a', minutes: 0)],
        [block('a', minute: 1440)],
        [
          block('a', groups: [
            PlanGroup(items: [PlanItem('category:   ')])
          ])
        ],
      ]) {
        expect(plan(invalid).validate, throwsFormatException);
      }
    });
  });
}
