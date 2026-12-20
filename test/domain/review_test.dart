import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/review.dart';

void main() {
  final start = DateTime(2026, 12, 19, 9),
      middle = DateTime(2026, 12, 19, 9, 30);
  final end = DateTime(2026, 12, 19, 10);
  const task = PilotTask(id: 't', title: 'Study', category: 'School');
  const other = PilotTask(id: 'b', title: 'Podcast', category: 'Rest');
  const goal = Goal(id: 'g', title: 'Learn', taskIds: ['t']);
  List<ReviewSegment> assess(PilotLog log, List<PilotBlock> blocks,
          {ReviewSettings settings = const ReviewSettings()}) =>
      assessLog(log,
          blocks: blocks,
          tasks: [task, other],
          goals: [goal],
          definitions: [],
          focusLists: [],
          settings: settings);
  test('split planned and unplanned segments and keep contribution separate',
      () {
    final log =
        PilotLog(id: 'l', taskId: 't', title: 'Study', start: start, end: end);
    final segments = assess(log, [
      PilotBlock(id: '1', taskId: 't', start: start, end: middle),
      PilotBlock(id: '2', taskId: 'b', start: middle, end: end)
    ]);
    expect(segments.map((s) => s.adherence),
        [Adherence.aligned, Adherence.deviation]);
    expect(segments.every((s) => s.goalEffects['g'] == Contribution.direct),
        isTrue);
  });
  test('authorized break is neutral and aligned', () {
    final result = assess(
        PilotLog(
            id: 'l',
            taskId: 'b',
            title: 'Podcast',
            start: start,
            end: end,
            context: 'break'),
        [],
        settings: const ReviewSettings(breakCategories: ['Rest'])).single;
    expect(result.adherence, Adherence.aligned);
    expect(result.goalEffects['g'], Contribution.neutral);
  });
  test('overlap produces one elapsed duration and mixed bucket', () {
    final first =
        PilotLog(id: '1', taskId: 't', title: 'Study', start: start, end: end);
    final second = PilotLog(
        id: '2', taskId: 'b', title: 'Podcast', start: middle, end: end);
    final blocks = [PilotBlock(id: 'x', taskId: 't', start: start, end: end)];
    final totals = reviewTotals(start, end, [
      first,
      second
    ], [
      for (final log in [first, second])
        LogAssessment(
            logId: log.id,
            fingerprint: log.id,
            createdAt: end,
            segments: assess(log, blocks))
    ], [
      task,
      other
    ]);
    expect(totals.elapsed, const Duration(hours: 1));
    expect(totals.activityTime, const Duration(minutes: 90));
    expect(totals.byAdherence[Adherence.aligned], const Duration(minutes: 30));
    expect(totals.byAdherence[Adherence.mixed], const Duration(minutes: 30));
  });
  test('uncertain evidence remains unknown', () {
    final log = PilotLog(
        id: 'u',
        taskId: 't',
        title: 'Study',
        start: start,
        end: end,
        latestStart: middle);
    expect(assess(log, []).single.adherence, Adherence.unknown);
  });
  test('explicit free-time policy aligns rest and suppresses Focus warning',
      () {
    final log = PilotLog(
        id: 'rest',
        taskId: other.id,
        title: other.title,
        start: start,
        end: end);
    final focus = FocusList(
        id: 'focus',
        title: 'Study focus',
        start: start,
        end: end,
        items: [const FocusRule(kind: FocusKind.goal, ref: 'g')]);
    final result = assessLog(log,
            blocks: [
              PilotBlock(
                  id: 'free',
                  taskId: task.id,
                  start: start,
                  end: end,
                  contextLabel: 'Free time',
                  allowedCategories: ['Rest']),
            ],
            tasks: [task, other],
            goals: [goal],
            definitions: [],
            focusLists: [focus],
            settings: const ReviewSettings())
        .single;
    expect(result.adherence, Adherence.aligned);
    expect(result.goalEffects['g'], Contribution.neutral);
    expect(result.focusWarning, isFalse);
    expect(result.reason, contains('Free time'));
  });
  test('unrestricted context permits unlinked logs only during that block', () {
    final log = PilotLog(id: 'free', title: 'A walk', start: start, end: end);
    final result = assess(log, [
      PilotBlock(
          id: 'free',
          taskId: task.id,
          start: start,
          end: middle,
          contextLabel: 'Personal time',
          unrestricted: true),
      PilotBlock(id: 'study', taskId: task.id, start: middle, end: end),
    ]);
    expect(
        result.map((s) => s.adherence), [Adherence.aligned, Adherence.unknown]);
    expect(result.first.goalEffects['g'], Contribution.unknown);
  });
  test(
      'allowed task within flexible schedule is unknown before guaranteed coverage',
      () {
    final log = PilotLog(
        id: 'allowed',
        taskId: other.id,
        title: other.title,
        start: start,
        end: end);
    final result = assess(log, [
      PilotBlock(
          id: 'free',
          taskId: task.id,
          start: start,
          end: end,
          latestStart: middle,
          contextLabel: 'Flexible break',
          allowedTaskIds: [other.id]),
    ]);
    expect(
        result.map((s) => s.adherence), [Adherence.unknown, Adherence.aligned]);
  });
}
