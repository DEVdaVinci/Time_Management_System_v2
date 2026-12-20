import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/calendar_time.dart';
import 'package:time_management_system/domain/templates.dart';

void main() {
  const zone = 'America/New_York';

  test('spring gap requires a different wall time instead of normalizing', () {
    final gap = resolveWallTime(zone, DateTime(2026, 3, 8), 150);
    expect(gap.isGap, isTrue);
    expect(gap.candidates, isEmpty);
    expect(
        () => gap.choose(),
        throwsA(isA<WallTimeException>()
            .having((e) => e.issue, 'issue', WallTimeIssue.gap)));
    final valid = resolveWallTime(zone, DateTime(2026, 3, 8), 210);
    expect(valid.choose(), DateTime.utc(2026, 3, 8, 7, 30));
  });

  test('repeated hour offers both offsets and requires an explicit choice', () {
    final fold = resolveWallTime(zone, DateTime(2026, 11, 1), 90);
    expect(fold.isRepeated, isTrue);
    expect(
        fold.candidates.map((c) => c.offsetLabel), ['UTC-04:00', 'UTC-05:00']);
    expect(fold.candidates.map((c) => c.instant),
        [DateTime.utc(2026, 11, 1, 5, 30), DateTime.utc(2026, 11, 1, 6, 30)]);
    expect(
        () => fold.choose(),
        throwsA(isA<WallTimeException>()
            .having((e) => e.issue, 'issue', WallTimeIssue.repeated)));
    expect(fold.choose(fold: FoldChoice.earlier),
        DateTime.utc(2026, 11, 1, 5, 30));
    expect(
        fold.choose(fold: FoldChoice.later), DateTime.utc(2026, 11, 1, 6, 30));
  });

  test('calendar boundaries use actual elapsed 23/25-hour days', () {
    final spring = calendarDayBounds(zone, DateTime(2026, 3, 8));
    final fall = calendarDayBounds(zone, DateTime(2026, 11, 1));
    expect(spring.end.difference(spring.start), const Duration(hours: 23));
    expect(fall.end.difference(fall.start), const Duration(hours: 25));
    expect(dateInZone(zone, DateTime.utc(2026, 3, 8, 2)),
        DateTime.utc(2026, 3, 7));
  });

  test(
      'zoned recurring rule keeps its civil date, original zone and wall clock',
      () {
    final original = RepeatRule(
        id: 'r',
        taskId: 't',
        startDay: DateTime(2026, 3, 1),
        weekdays: {DateTime.sunday},
        startMinute: 540,
        minutes: 30,
        zoneId: zone);
    final rule = RepeatRule.fromRow(original.toRow());
    expect(rule.zoneId, zone);
    final blocks = rule.expand(DateTime(2026, 3, 1), DateTime(2026, 3, 8));
    expect(blocks.map((b) => b.start),
        [DateTime.utc(2026, 3, 1, 14), DateTime.utc(2026, 3, 8, 13)]);
    expect(blocks.map((b) => b.id),
        ['recurrence:r:2026-03-01', 'recurrence:r:2026-03-08']);
    expect(blocks.every((b) => b.zoneId == zone), isTrue);
    expect(
        blocks.every(
            (b) => b.end.difference(b.start) == const Duration(minutes: 30)),
        isTrue);
  });

  test('recurrence exposes transition issue independently of valid dates', () {
    final recurrence = RepeatRule(
        id: 'r',
        taskId: 't',
        startDay: DateTime(2026, 3, 1),
        weekdays: {DateTime.sunday},
        startMinute: 150,
        minutes: 30,
        zoneId: zone);
    final result = recurrence.expandWithIssues(
        DateTime(2026, 3, 1), DateTime(2026, 3, 15));
    expect(result.blocks.length, 2);
    expect(result.issues.single.issue, WallTimeIssue.gap);
    expect(result.issues.single.date, DateTime.utc(2026, 3, 8));
    expect(() => recurrence.expand(DateTime(2026, 3, 1), DateTime(2026, 3, 15)),
        throwsA(isA<WallTimeException>()));
  });

  test('recurring repeated hour persists selected fold through serialization',
      () {
    final original = RepeatRule(
        id: 'r',
        taskId: 't',
        startDay: DateTime(2026, 11, 1),
        weekdays: {DateTime.sunday},
        startMinute: 90,
        minutes: 20,
        zoneId: zone,
        foldChoice: FoldChoice.later);
    final rule = RepeatRule.fromRow(original.toRow());
    expect(rule.foldChoice, FoldChoice.later);
    expect(
        rule.expand(DateTime(2026, 11, 1), DateTime(2026, 11, 1)).single.start,
        DateTime.utc(2026, 11, 1, 6, 30));
  });
}
