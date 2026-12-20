import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';

const warmup =
    WorkDefinition(id: 'warm', title: 'Warm up', kind: WorkKind.action);
const press =
    WorkDefinition(id: 'press', title: 'Press', kind: WorkKind.action);
const slot = WorkDefinition(
    id: 'slot',
    title: 'Shoulder work',
    kind: WorkKind.action,
    alternatives: ['press']);
const workout = WorkDefinition(
    id: 'workout',
    title: 'Workout',
    kind: WorkKind.activity,
    components: [
      WorkComponent(childId: 'warm'),
      WorkComponent(childId: 'slot')
    ]);

void main() {
  test(
      'snapshot requires substitution and retains titles independent of updates',
      () {
    final graph = WorkGraph([warmup, press, slot, workout]);
    expect(() => graph.snapshotSteps(['workout']), throwsArgumentError);
    final snapshot =
        graph.snapshotSteps(['workout'], selections: {'slot': 'press'});
    expect(snapshot.map((s) => s.title),
        ['Workout', 'Warm up', 'Shoulder work', 'Press']);
    const changed =
        WorkDefinition(id: 'press', title: 'New name', kind: WorkKind.action);
    final next = WorkGraph([warmup, changed, slot, workout])
        .snapshotSteps(['workout'], selections: {'slot': 'press'});
    expect(next.last.title, 'New name');
    expect(snapshot.last.title, 'Press');
  });
  test('reject duplicate action identity and cycles', () {
    const duplicate = WorkDefinition(
        id: 'a',
        title: 'Duplicate',
        kind: WorkKind.activity,
        components: [
          WorkComponent(childId: 'warm'),
          WorkComponent(childId: 'warm')
        ]);
    expect(
        () => WorkGraph([warmup, duplicate]).validate(), throwsArgumentError);
    const cyclic = WorkDefinition(
        id: 'loop',
        title: 'Loop',
        kind: WorkKind.action,
        components: [WorkComponent(childId: 'loop')]);
    expect(() => WorkGraph([cyclic]).validate(), throwsArgumentError);
  });
  test('count shared task once across multiple parent goals', () {
    const task = PilotTask(id: 't', title: 'Study', completed: true);
    const parent = Goal(id: 'root', title: 'Parent');
    const first =
        Goal(id: 'first', title: 'First', parentIds: ['root'], taskIds: ['t']);
    const second = Goal(
        id: 'second', title: 'Second', parentIds: ['root'], taskIds: ['t']);
    final graph = GoalGraph([parent, first, second], [task]);
    graph.validate();
    final result = graph.result(const GoalCriterion(
        id: 'c',
        title: 'Completion',
        method: CriterionMethod.count,
        goalIds: ['first', 'second']));
    expect(result.total, 1);
    expect(result.progress, 100);
  });
  test('measurement comparison and continuous goal are independent', () {
    final criterion = GoalCriterion(
        id: 'c',
        title: 'Savings',
        kind: CriterionKind.continuous,
        method: CriterionMethod.measurement,
        target: 100,
        baseline: 0,
        observations: [Measurement(at: DateTime(2026), value: 80)]);
    final goal = Goal(id: 'g', title: 'Reserve', criteria: [criterion]);
    final graph = GoalGraph([goal], []);
    expect(graph.result(criterion).progress, 80);
    expect(graph.result(criterion).met, isFalse);
    expect(graph.isComplete(goal), isFalse);
  });
  test('explicit focus exclusion wins across active overlapping lists', () {
    final start = DateTime(2026, 12, 19), end = DateTime(2026, 12, 20);
    const task = PilotTask(id: 't', title: 'Study');
    const goal = Goal(id: 'g', title: 'Learn', taskIds: ['t']);
    final lists = [
      FocusList(
          id: '1',
          title: 'Day',
          start: start,
          end: end,
          items: const [FocusRule(kind: FocusKind.goal, ref: 'g')]),
      FocusList(
          id: '2',
          title: 'Exception',
          start: start,
          end: end,
          items: const [
            FocusRule(kind: FocusKind.task, ref: 't', include: false)
          ]),
    ];
    final result =
        resolveFocus(start, lists, GoalGraph([goal], [task]), WorkGraph([]));
    expect(result.included, {'goal:g'});
    expect(result.excluded, {'task:t'});
    expect(result.sources['task:t']!.length, 2);
  });
}
