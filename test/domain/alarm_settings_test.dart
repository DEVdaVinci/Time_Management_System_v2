import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/alarm_settings.dart';
import 'package:time_management_system/domain/pilot_store.dart';

void main() {
  final at = DateTime(2026, 12, 21, 9);
  test('check-in alarm intent survives persistence and occurrence calculation',
      () {
    final rule = AlarmRule(
        id: 'check-in',
        title: 'Check in',
        kind: AlarmKind.clock,
        anchor: at,
        opensCheckIn: true);
    expect(AlarmRule.fromRow(rule.toRow()).opensCheckIn, isTrue);
    expect(rule.withEnabled(false).opensCheckIn, isTrue);
    expect(AlarmRule.fromRow(rule.toRow()..remove('opensCheckIn')).opensCheckIn,
        isFalse);
    expect(
        calculateAlarmOccurrences(
                [rule], [], at.subtract(const Duration(minutes: 1)))
            .single
            .opensCheckIn,
        isTrue);
  });
  test(
      'interval cues are anchored, pause suppresses, and missed cues do not fire',
      () {
    final rule = AlarmRule(
        id: 'r',
        title: 'Focus',
        kind: AlarmKind.interval,
        anchor: at,
        delaySeconds: 300);
    final now = at.add(const Duration(minutes: 7));
    final occurrences = calculateAlarmOccurrences([rule], [], now,
        horizon: const Duration(minutes: 10));
    expect(occurrences.map((cue) => cue.at).toList(), [
      at.add(const Duration(minutes: 10)),
      at.add(const Duration(minutes: 15))
    ]);
    expect(
        calculateAlarmOccurrences([rule.withEnabled(false)], [], now), isEmpty);
  });
  test(
      'fraction cues recompute on extension and closing the break cancels them',
      () {
    final rule = AlarmRule(
        id: 'q',
        title: 'Quarter cue',
        kind: AlarmKind.fraction,
        anchor: at,
        fractionPercent: 25);
    final first = PilotSession(
        id: 'session',
        startedAt: at,
        mode: 'break',
        plannedEnd: at.add(const Duration(minutes: 15)));
    final extended = PilotSession(
        id: 'session',
        startedAt: at,
        mode: 'break',
        plannedEnd: at.add(const Duration(minutes: 20)));
    final now = at.add(const Duration(minutes: 1));
    final a = calculateAlarmOccurrences([rule], [first], now).single;
    final b = calculateAlarmOccurrences([rule], [extended], now).single;
    expect(a.at, at.add(const Duration(minutes: 3, seconds: 45)));
    expect(b.at, at.add(const Duration(minutes: 5)));
    expect(b.key, isNot(a.key));
    final finished = PilotSession(
        id: 'session',
        startedAt: at,
        mode: 'break',
        endedAt: now,
        plannedEnd: first.plannedEnd);
    expect(calculateAlarmOccurrences([rule], [finished], now), isEmpty);
  });
  test('work activity conflicting with schedule is a detected deviation', () {
    final schedule = [
      PilotBlock(
          id: 'b',
          taskId: 'planned',
          start: at,
          end: at.add(const Duration(hours: 1)))
    ];
    final log = PilotLog(
        id: 'l',
        taskId: 'unplanned',
        title: 'Other',
        start: at,
        end: at.add(const Duration(minutes: 15)));
    expect(detectedDeviation([log], schedule, at), true);
    final breakLog = PilotLog(
        id: 'l2',
        taskId: 'unplanned',
        title: 'Break',
        context: 'break',
        start: at,
        end: log.end);
    expect(detectedDeviation([breakLog], schedule, at), false);
    expect(detectedDeviation([], schedule, at), false);
  });
  test(
      'typed check-in snapshot preserves custom answers and requires required fields',
      () {
    const question =
        CheckInQuestion(id: 'q', prompt: 'How is work?', required: true);
    final empty = ConfigurableCheckIn(
        id: 'draft', startedAt: at, answers: {}, questions: [question]);
    expect(empty.complete, false);
    expect(empty.toPilot, throwsStateError);
    final answered = ConfigurableCheckIn(
        id: 'draft',
        startedAt: at,
        answers: {'q': 'Good'},
        questions: [question]);
    expect(answered.toPilot().notes, 'How is work?: Good');
  });
}
