import 'pilot_store.dart';

DateTime localDay(DateTime value) =>
    DateTime(value.year, value.month, value.day);
DateTime addLocalDays(DateTime value, int days) =>
    DateTime(value.year, value.month, value.day + days);
String dateKey(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

class TemplateSlot {
  const TemplateSlot(
      {required this.id,
      required this.minutes,
      this.taskId,
      this.category = '',
      this.required = true,
      this.fixedMinute,
      this.relativeMinutes = 0});
  final String id;
  final int minutes, relativeMinutes;
  final int? fixedMinute;
  final String? taskId;
  final String category;
  final bool required;

  bool accepts(PilotTask task) =>
      !task.archived &&
      !task.effectiveCompleted &&
      (taskId != null
          ? task.id == taskId
          : category.isEmpty || task.category == category);

  Row toRow() => {
        'id': id,
        'minutes': minutes,
        'taskId': taskId,
        'category': category,
        'required': required,
        'fixedMinute': fixedMinute,
        'relativeMinutes': relativeMinutes
      };
  factory TemplateSlot.fromRow(Row r) => TemplateSlot(
      id: r['id'] as String,
      minutes: r['minutes'] as int,
      taskId: r['taskId'] as String?,
      category: r['category'] as String,
      required: r['required'] as bool,
      fixedMinute: r['fixedMinute'] as int?,
      relativeMinutes: r['relativeMinutes'] as int);
}

class RoutineTemplate {
  const RoutineTemplate(
      {required this.id,
      required this.title,
      required this.capacityMinutes,
      required this.slots,
      this.anchorMinute = 540,
      this.ordered = true});
  final String id, title;
  final int capacityMinutes, anchorMinute;
  final List<TemplateSlot> slots;
  final bool ordered;
  Row toRow() => {
        'id': id,
        'title': title,
        'capacityMinutes': capacityMinutes,
        'anchorMinute': anchorMinute,
        'ordered': ordered,
        'slots': slots.map((slot) => slot.toRow()).toList()
      };
  factory RoutineTemplate.fromRow(Row r) => RoutineTemplate(
      id: r['id'] as String,
      title: r['title'] as String,
      capacityMinutes: r['capacityMinutes'] as int,
      anchorMinute: r['anchorMinute'] as int,
      ordered: r['ordered'] as bool,
      slots: (r['slots'] as List)
          .map((slot) =>
              TemplateSlot.fromRow((slot as Map).cast<String, Object?>()))
          .toList());
}

class RepeatRule {
  const RepeatRule(
      {required this.id,
      required this.taskId,
      required this.startDay,
      required this.weekdays,
      required this.startMinute,
      required this.minutes,
      this.endDay,
      this.enabled = true});
  final String id, taskId;
  final DateTime startDay;
  final DateTime? endDay;
  final Set<int> weekdays;
  final int startMinute, minutes;
  final bool enabled;
  Row toRow() => {
        'id': id,
        'taskId': taskId,
        'startDay': stamp(localDay(startDay)),
        'endDay': maybeStamp(endDay == null ? null : localDay(endDay!)),
        'weekdays': weekdays.toList()..sort(),
        'startMinute': startMinute,
        'minutes': minutes,
        'enabled': enabled
      };
  factory RepeatRule.fromRow(Row r) => RepeatRule(
      id: r['id'] as String,
      taskId: r['taskId'] as String,
      startDay: time(r['startDay']),
      endDay: maybeTime(r['endDay']),
      weekdays: (r['weekdays'] as List).cast<int>().toSet(),
      startMinute: r['startMinute'] as int,
      minutes: r['minutes'] as int,
      enabled: r['enabled'] as bool);
  String occurrenceId(DateTime day) => 'recurrence:$id:${dateKey(day)}';
  List<PilotBlock> expand(DateTime from, DateTime through) {
    if (!enabled) return [];
    if (weekdays.isEmpty ||
        weekdays.any((value) => value < 1 || value > 7) ||
        minutes <= 0 ||
        startMinute < 0 ||
        startMinute >= 1440 ||
        (endDay != null && localDay(endDay!).isBefore(localDay(startDay)))) {
      throw ArgumentError('Invalid recurring schedule');
    }
    final first = localDay(from).isAfter(localDay(startDay))
        ? localDay(from)
        : localDay(startDay);
    final last = endDay != null && localDay(endDay!).isBefore(localDay(through))
        ? localDay(endDay!)
        : localDay(through);
    final result = <PilotBlock>[];
    for (var day = first; !day.isAfter(last); day = addLocalDays(day, 1)) {
      if (!weekdays.contains(day.weekday)) continue;
      final start = DateTime(
          day.year, day.month, day.day, startMinute ~/ 60, startMinute % 60);
      result.add(PilotBlock(
          id: occurrenceId(day),
          taskId: taskId,
          start: start,
          end: start.add(Duration(minutes: minutes))));
    }
    return result;
  }
}

class TemplatePreview {
  const TemplatePreview(
      this.blocks, this.occupiedMinutes, this.capacityMinutes);
  final List<PilotBlock> blocks;
  final int occupiedMinutes, capacityMinutes;
  bool get fits => occupiedMinutes <= capacityMinutes;
}

TemplatePreview previewTemplate(RoutineTemplate template, DateTime date,
    List<PilotTask> tasks, Map<String, String> selections,
    {List<String>? order, int? anchorMinute}) {
  if (template.capacityMinutes <= 0 ||
      template.anchorMinute < 0 ||
      template.anchorMinute >= 1440 ||
      template.slots.isEmpty ||
      template.slots.map((slot) => slot.id).toSet().length !=
          template.slots.length) {
    throw ArgumentError('Invalid template or capacity');
  }
  final ordered = order ?? template.slots.map((slot) => slot.id).toList();
  if (ordered.length != template.slots.length ||
      ordered.toSet().length != ordered.length ||
      !ordered.toSet().containsAll(template.slots.map((slot) => slot.id))) {
    throw ArgumentError('Invalid slot order');
  }
  if (template.ordered &&
      ordered.join('|') != template.slots.map((slot) => slot.id).join('|')) {
    throw ArgumentError('This template requires the original order');
  }
  final minute = anchorMinute ?? template.anchorMinute;
  if (minute < 0 || minute >= 1440) throw ArgumentError('Invalid anchor');
  var cursor =
      DateTime(date.year, date.month, date.day, minute ~/ 60, minute % 60);
  final blocks = <PilotBlock>[];
  for (final id in ordered) {
    final slot = template.slots.firstWhere((value) => value.id == id);
    if (slot.minutes <= 0 ||
        slot.relativeMinutes < 0 ||
        (slot.fixedMinute != null &&
            (slot.fixedMinute! < 0 || slot.fixedMinute! >= 1440))) {
      throw ArgumentError('Invalid slot timing');
    }
    final taskId = selections[id];
    if (taskId == null) {
      if (slot.required) {
        throw StateError('Select a task for each required slot.');
      }
      continue;
    }
    if (!tasks.any((task) => task.id == taskId && slot.accepts(task))) {
      throw StateError('Selected task does not meet slot criteria.');
    }
    final fixed = slot.fixedMinute;
    final start = fixed == null
        ? cursor.add(Duration(minutes: slot.relativeMinutes))
        : DateTime(date.year, date.month, date.day, fixed ~/ 60, fixed % 60);
    if (template.ordered && blocks.isNotEmpty && start.isBefore(cursor)) {
      throw StateError('Fixed anchor conflicts with the required order.');
    }
    final end = start.add(Duration(minutes: slot.minutes));
    blocks.add(PilotBlock(
        id: 'template:${template.id}:${dateKey(date)}:${slot.id}',
        taskId: taskId,
        start: start,
        end: end));
    cursor = end;
  }
  final sorted = [...blocks]..sort((a, b) => a.start.compareTo(b.start));
  var occupied = 0;
  DateTime? coveredUntil;
  for (final block in sorted) {
    final from = coveredUntil == null || block.start.isAfter(coveredUntil)
        ? block.start
        : coveredUntil;
    if (block.end.isAfter(from)) {
      occupied += block.end.difference(from).inMinutes;
      coveredUntil = block.end;
    }
  }
  return TemplatePreview(blocks, occupied, template.capacityMinutes);
}
