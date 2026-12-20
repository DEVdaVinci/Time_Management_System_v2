import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/templates.dart';

void main() {
  const task = PilotTask(id: 't', title: 'Study', category: 'Learning');
  const template = RoutineTemplate(
      id: 'template',
      title: 'Morning',
      capacityMinutes: 45,
      slots: [
        TemplateSlot(id: 'one', minutes: 30, taskId: 't'),
        TemplateSlot(
            id: 'two',
            minutes: 15,
            category: 'Learning',
            relativeMinutes: 5,
            required: false),
      ]);
  test(
      'template relative anchor, capacity, stable materialized IDs and category',
      () {
    final day = DateTime(2026, 12, 21);
    final preview =
        previewTemplate(template, day, [task], {'one': 't', 'two': 't'});
    expect(preview.fits, true);
    expect(preview.occupiedMinutes, 45);
    expect(preview.blocks[1].start, DateTime(2026, 12, 21, 9, 35));
    expect(preview.blocks.map((block) => block.id).toSet().length, 2);
    expect(
        previewTemplate(template, day, [task], {'one': 't'}).blocks.single.id,
        preview.blocks.first.id);
    expect(() => previewTemplate(template, day, [task], {}), throwsStateError);
    expect(
        () => previewTemplate(
            template, day, [task], {'one': 't', 'two': 'missing'}),
        throwsStateError);
  });
  test('required order and capacity check', () {
    final day = DateTime(2026, 12, 21);
    expect(
        () => previewTemplate(template, day, [task], {'one': 't'},
            order: ['two', 'one']),
        throwsArgumentError);
    const short = RoutineTemplate(
        id: 'short',
        title: 'Short',
        capacityMinutes: 20,
        slots: [
          TemplateSlot(id: 'one', minutes: 30, taskId: 't'),
        ]);
    expect(previewTemplate(short, day, [task], {'one': 't'}).fits, false);
  });
  test(
      'weekly recurrence expands selected days and keeps stable occurrence identities',
      () {
    final rule = RepeatRule(
        id: 'r',
        taskId: 't',
        startDay: DateTime(2026, 12, 21),
        endDay: DateTime(2026, 12, 29),
        weekdays: {DateTime.monday, DateTime.wednesday},
        startMinute: 555,
        minutes: 30);
    final blocks = rule.expand(DateTime(2026, 12, 20), DateTime(2027, 1, 1));
    expect(blocks.map((block) => block.start.day).toList(), [21, 23, 28]);
    expect(blocks.first.start, DateTime(2026, 12, 21, 9, 15));
    expect(blocks.first.end, DateTime(2026, 12, 21, 9, 45));
    expect(
        rule.expand(DateTime(2026, 12, 23), DateTime(2026, 12, 24)).single.id,
        blocks[1].id);
  });
}
