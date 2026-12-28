import 'pilot_store.dart';
import 'planning.dart';

enum WorkRule { automatic, include, exclude }

class WorkIndex {
  WorkIndex(List<PilotTask> tasks, List<WorkDefinition> definitions,
      List<Goal> goals, this.rules) {
    final byTask = {for (final t in tasks) t.id: t};
    final byDefinition = {for (final d in definitions) d.id: d};
    final byGoal = {for (final goal in goals) goal.id: goal};

    // Follow goal ancestry regardless of storage order. Only actual task steps
    // are evidence of which alternative the user chose for a generalized slot.
    final goalPaths = <String, String>{};
    String goalPath(Goal goal) {
      final cached = goalPaths[goal.id];
      if (cached != null) return cached;
      goalPaths[goal.id] = goal.title;
      for (final parentId in goal.parentIds) {
        final parent = byGoal[parentId];
        if (parent != null) {
          return goalPaths[goal.id] = '${goalPath(parent)} via ${goal.title}';
        }
      }
      return goal.title;
    }

    void connect(String id, String path) {
      if (paths.containsKey(id)) return;
      paths[id] = path;
      final definition = byDefinition[id];
      if (definition != null) {
        for (final child in definition.components) {
          connect(child.childId, '$path via ${definition.title}');
        }
      }
      final task = byTask[id];
      if (task != null) {
        for (final step in task.steps) {
          if (step.sourceId != null) {
            connect(step.sourceId!, '$path via ${task.title}');
          }
        }
      }
    }

    for (final goal in goals) {
      final path = goalPath(goal);
      for (final criterion in goal.criteria) {
        for (final id in criterion.taskIds) {
          connect(id, '$path via ${criterion.title}');
        }
      }
      for (final id in goal.taskIds) {
        connect(id, path);
      }
    }
  }
  final Map<String, WorkRule> rules;
  final paths = <String, String>{};
  bool? counts(String? id) => switch (rules[id]) {
        WorkRule.include => true,
        WorkRule.exclude => false,
        _ => paths.containsKey(id) ? true : null
      };
  String explain(String? id) => switch (rules[id]) {
        WorkRule.include => 'Work · included by you',
        WorkRule.exclude => 'Excluded from Work by you',
        _ => paths.containsKey(id) ? 'Work · ${paths[id]}' : 'Work unclassified'
      };

  /// Union exact Work intervals clipped to the requested half-open period.
  /// Distinct endpoints specified as bounds denote uncertainty even when the
  /// user supplied a known duration: overlap cannot be determined in that case.
  Duration total(Iterable<PilotLog> logs, DateTime from, DateTime to) =>
      elapsedCoverage([
        for (final l in logs)
          if (counts(l.taskId ?? l.definitionId) == true &&
              (l.latestStart == null ||
                  l.latestStart!.isAtSameMomentAs(l.start)) &&
              (l.latestEnd == null || l.latestEnd!.isAtSameMomentAs(l.end)) &&
              l.start.isBefore(to) &&
              l.end.isAfter(from))
            PilotLog(
                id: l.id,
                title: l.title,
                start: l.start.isBefore(from) ? from : l.start,
                end: l.end.isAfter(to) ? to : l.end)
      ]);
}

class PlanItem {
  PlanItem(this.ref,
      {this.required = true,
      this.minutes = 0,
      this.status = 'pending',
      this.choice});
  String ref;
  bool required;
  int minutes;
  String status;
  String? choice;
  bool get pending => status == 'pending';
  String? get selected => ref.startsWith('object:') ? ref.substring(7) : choice;
  Row toRow() => {
        'ref': ref,
        'required': required,
        'minutes': minutes,
        'status': status,
        'choice': choice
      };
  factory PlanItem.fromRow(Row r) => PlanItem(r['ref'] as String,
      required: r['required'] as bool,
      minutes: r['minutes'] as int,
      status: r['status'] as String,
      choice: r['choice'] as String?);
}

class PlanGroup {
  PlanGroup({this.ordered = true, List<PlanItem>? items}) : items = items ?? [];
  bool ordered;
  final List<PlanItem> items;
  Iterable<PlanItem> get available sync* {
    for (final item in items.where((e) => e.pending)) {
      yield item;
      if (ordered && item.required) break;
    }
  }

  Row toRow() =>
      {'ordered': ordered, 'items': items.map((e) => e.toRow()).toList()};
  factory PlanGroup.fromRow(Row r) => PlanGroup(
      ordered: r['ordered'] as bool,
      items: rows(r['items']).map(PlanItem.fromRow).toList());
}

class DayBlock {
  DayBlock(
      {required this.id,
      required this.name,
      required this.minute,
      this.minutes = 60,
      this.window = 0,
      this.type = 'Routine',
      this.after,
      this.offset = 0,
      List<PlanGroup>? groups})
      : groups = groups ?? [];
  final String id;
  String name, type;
  int minute, minutes, window, offset;
  String? after;
  final List<PlanGroup> groups;
  Iterable<PlanItem> get items => groups.expand((g) => g.items);
  Iterable<PlanItem> get available sync* {
    for (final g in groups) {
      yield* g.available;
      if (g.items.any((e) => e.pending && e.required)) break;
    }
  }

  Row toRow() => {
        'id': id,
        'name': name,
        'type': type,
        'minute': minute,
        'minutes': minutes,
        'window': window,
        'after': after,
        'offset': offset,
        'groups': groups.map((g) => g.toRow()).toList()
      };
  factory DayBlock.fromRow(Row r) => DayBlock(
      id: r['id'] as String,
      name: r['name'] as String,
      type: r['type'] as String,
      minute: r['minute'] as int,
      minutes: r['minutes'] as int,
      window: r['window'] as int,
      after: r['after'] as String?,
      offset: r['offset'] as int,
      groups: rows(r['groups']).map(PlanGroup.fromRow).toList());
}

class DayPlan {
  DayPlan(this.id, this.title, this.date, this.blocks);
  final String id, title;
  final DateTime? date;
  final List<DayBlock> blocks;
  Row toRow() => {
        'id': id,
        'title': title,
        'date': date?.toIso8601String(),
        'blocks': blocks.map((b) => b.toRow()).toList()
      };
  factory DayPlan.fromRow(Row r) => DayPlan(
      r['id'] as String,
      r['title'] as String,
      r['date'] == null ? null : DateTime.parse(r['date'] as String),
      rows(r['blocks']).map(DayBlock.fromRow).toList());
  List<DayBlock> copyBlocks() {
    final ids = {for (final b in blocks) b.id: newId()};
    return [
      for (final b in blocks)
        DayBlock.fromRow(b.toRow()
          ..['id'] = ids[b.id]
          ..['after'] = ids[b.after])
          ..items.forEach((i) {
            i.status = 'pending';
            i.choice = null;
          })
    ];
  }

  void validate() {
    schedule();
  }

  void _validateFields() {
    final seen = <String>{};
    if (id.trim().isEmpty || title.trim().isEmpty) {
      throw const FormatException('Name the plan.');
    }
    for (final b in blocks) {
      if (b.id.trim().isEmpty ||
          b.name.trim().isEmpty ||
          b.type.trim().isEmpty ||
          b.minutes <= 0 ||
          b.window < 0 ||
          b.minute < 0 ||
          b.minute >= 1440 ||
          b.minutes > 1440 ||
          b.window > 1440 - b.minutes ||
          b.offset < 0 ||
          b.offset > 0x7fffffffffffffff ~/ Duration.microsecondsPerMinute ||
          b.after != null && !seen.contains(b.after) ||
          !seen.add(b.id)) {
        throw const FormatException('Check block names, order and timing.');
      }
      for (final i in b.items) {
        if ((i.choice != null &&
                (i.choice!.trim().isEmpty || i.ref.startsWith('object:'))) ||
            (i.status == 'done' && i.selected == null) ||
            !RegExp(r'^(object|category|focus|activity):.*\S')
                .hasMatch(i.ref) ||
            i.minutes < 0 ||
            !{'pending', 'done', 'skipped'}.contains(i.status)) {
          throw const FormatException('Invalid plan item.');
        }
      }
    }
  }

  List<PilotBlock> schedule() {
    _validateFields();
    try {
      return _schedule();
    } on ArgumentError {
      throw const FormatException('Block timing exceeds the calendar range.');
    }
  }

  List<PilotBlock> _schedule() {
    final day = date ?? DateTime(2000);
    final scheduled = <String, PilotBlock>{};
    for (final b in blocks) {
      final prior = scheduled[b.after];
      final start = prior == null
          ? DateTime(
              day.year, day.month, day.day, b.minute ~/ 60, b.minute % 60)
          : prior.end.add(Duration(minutes: b.offset));
      final end = start.add(Duration(minutes: b.minutes));
      final flex = Duration(minutes: b.window) +
          (prior?.latestEnd?.difference(prior.end) ?? Duration.zero);
      scheduled[b.id] = PilotBlock(
          id: 'plan:$id:${b.id}',
          taskId: 'plan:${b.id}',
          contextLabel: '${b.type} · ${b.name}',
          start: start,
          end: end,
          latestStart: flex == Duration.zero ? null : start.add(flex),
          latestEnd: flex == Duration.zero ? null : end.add(flex),
          allowedTaskIds: [
            for (final i in b.items)
              if (i.selected != null) i.selected!
          ],
          allowedCategories: [
            for (final i in b.items)
              if (i.selected == null)
                i.ref.startsWith('category:') ? i.ref.substring(9) : i.ref
          ]);
    }
    return scheduled.values.toList();
  }
}
