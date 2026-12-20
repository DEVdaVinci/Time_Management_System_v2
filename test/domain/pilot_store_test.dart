import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';

void main() {
  test('UUID IDs are distinct and valid version 4 strings', () {
    final ids = List.generate(100, (_) => newId());
    expect(ids.toSet().length, 100);
    expect(
        ids.every((id) => RegExp(
                r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(id)),
        isTrue);
  });

  test('required leaves complete a task while optional branches do not', () {
    const task =
        PilotTask(id: 'task', title: 'Workout', actionCompletion: true, steps: [
      PilotStep(id: 'a', title: 'Warm-up', completed: true),
      PilotStep(id: 'b', title: 'Strength', required: false),
      PilotStep(id: 'c', title: 'Extra lift', parentId: 'b'),
    ]);
    expect(task.effectiveCompleted, isTrue);
    const unfinished = PilotTask(
        id: 'task',
        title: 'Workout',
        actionCompletion: true,
        steps: [PilotStep(id: 'a', title: 'Warm-up')]);
    expect(unfinished.effectiveCompleted, isFalse);
  });

  test('coverage uses union of exact logs', () {
    final start = DateTime(2026, 12, 19, 9);
    final first = PilotLog(
        id: '1',
        title: 'Cleaning',
        start: start,
        end: start.add(const Duration(hours: 1)));
    final second = PilotLog(
        id: '2',
        title: 'Podcast',
        start: start.add(const Duration(minutes: 30)),
        end: first.end);
    expect(elapsedCoverage([first, second]), const Duration(hours: 1));
  });

  test('duration correlation rejects incompatible ranges', () {
    final start = DateTime(2026, 12, 19, 9);
    final end = start.add(const Duration(minutes: 20));
    expect(
        () => validateInterval(start, end,
            latestStart: start.add(const Duration(minutes: 10)),
            latestEnd: end.add(const Duration(minutes: 5)),
            fixedSeconds: 1200),
        throwsArgumentError);
    expect(
        () => validateInterval(start, end,
            latestStart: start.add(const Duration(minutes: 10)),
            latestEnd: end.add(const Duration(minutes: 10)),
            fixedSeconds: 1200),
        returnsNormally);
  });
}
