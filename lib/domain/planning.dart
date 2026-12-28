import 'pilot_store.dart';

enum WorkKind { action, activity, undefined }

class WorkComponent {
  const WorkComponent({required this.childId, this.required = true});
  final String childId;
  final bool required;
  Row toRow() => {'childId': childId, 'required': required};
  factory WorkComponent.fromRow(Row r) => WorkComponent(
      childId: r['childId'] as String, required: r['required'] as bool);
}

class WorkDefinition {
  const WorkDefinition(
      {required this.id,
      required this.title,
      required this.kind,
      this.standalone = false,
      this.description = '',
      this.components = const [],
      this.alternatives = const [],
      this.archived = false});
  final String id, title, description;
  final WorkKind kind;
  final bool standalone;
  final List<WorkComponent> components;
  final List<String> alternatives;
  final bool archived;
  Row toRow() => {
        'id': id,
        'title': title,
        'kind': kind.name,
        if (standalone) 'standalone': true,
        'description': description,
        'components': components.map((c) => c.toRow()).toList(),
        'alternatives': alternatives,
        'archived': archived
      };
  factory WorkDefinition.fromRow(Row r) => WorkDefinition(
      id: r['id'] as String,
      title: r['title'] as String,
      standalone: r['standalone'] == true,
      kind: WorkKind.values.byName(r['kind'] as String),
      description: r['description'] as String,
      components: rows(r['components']).map(WorkComponent.fromRow).toList(),
      alternatives: strings(r['alternatives']),
      archived: r['archived'] as bool);
}

List<String> strings(Object? value) => (value as List).cast<String>();
List<Row> rows(Object? value) =>
    (value as List).map((r) => (r as Map).cast<String, Object?>()).toList();

class WorkGraph {
  WorkGraph(Iterable<WorkDefinition> definitions)
      : items = {for (final item in definitions) item.id: item};
  final Map<String, WorkDefinition> items;

  void validate() {
    final visited = <String>{};
    final pending = <String>{};
    void visit(String id) {
      if (visited.contains(id)) return;
      if (!pending.add(id)) throw ArgumentError('Circular work definition.');
      final item =
          items[id] ?? (throw ArgumentError('Unknown work definition: $id'));
      if (item.title.trim().isEmpty) throw ArgumentError('Enter a title.');
      if (item.kind == WorkKind.undefined &&
          (item.components.isNotEmpty || item.alternatives.isNotEmpty)) {
        throw ArgumentError('Define the type before adding components.');
      }
      if (item.kind == WorkKind.activity && item.alternatives.isNotEmpty) {
        throw ArgumentError('Only actions can define alternatives.');
      }
      if (item.components.isNotEmpty && item.alternatives.isNotEmpty) {
        throw ArgumentError('A generalized action must be a leaf slot.');
      }
      for (final child in item.components) {
        visit(child.childId);
        if (items[child.childId]!.kind == WorkKind.undefined) {
          throw ArgumentError('Define this component first.');
        }
        if (item.kind == WorkKind.action &&
            items[child.childId]!.kind != WorkKind.action) {
          throw ArgumentError('Actions can contain only actions.');
        }
      }
      for (final choice in item.alternatives) {
        visit(choice);
        final alternative = items[choice]!;
        if (alternative.kind != WorkKind.action ||
            alternative.alternatives.isNotEmpty) {
          throw ArgumentError('An alternative must be a concrete action.');
        }
      }
      pending.remove(id);
      visited.add(id);
      if (item.kind == WorkKind.activity) {
        _checkActivity(item, leafIds(id));
      }
    }

    for (final id in items.keys) {
      visit(id);
    }
  }

  void _checkActivity(WorkDefinition item, Set<String> leaves) {
    if (item.kind == WorkKind.activity &&
        !(item.standalone && item.components.isEmpty) &&
        leaves.length < 2) {
      throw ArgumentError('An activity needs two distinct actions.');
    }
  }

  Set<String> leafIds(String id) {
    final item = items[id]!;
    return item.components.isEmpty
        ? {id}
        : {for (final child in item.components) ...leafIds(child.childId)};
  }

  List<PilotStep> snapshotSteps(List<String> roots,
      {Map<String, String> selections = const {}}) {
    validate();
    if (roots.isEmpty) throw ArgumentError('Choose at least one definition.');
    final result = <PilotStep>[];
    Set<String> add(String id, String? parentId, bool required) {
      final item = items[id] ?? (throw ArgumentError('Unknown definition.'));
      if (item.kind == WorkKind.undefined) {
        throw ArgumentError('Define the type before scheduling task steps.');
      }
      if (item.archived) {
        throw ArgumentError('An archived definition cannot be scheduled.');
      }
      final stepId = newId();
      if (item.alternatives.isNotEmpty) {
        final choice = selections[id];
        if (choice == null || !item.alternatives.contains(choice)) {
          throw ArgumentError(
              'Select an eligible alternative for ${item.title}.');
        }
        result.add(PilotStep(
            id: stepId,
            title: item.title,
            parentId: parentId,
            sourceId: id,
            required: required));
        return add(choice, stepId, true);
      }
      result.add(PilotStep(
          id: stepId,
          title: item.title,
          parentId: parentId,
          sourceId: id,
          required: required));
      final leaves = <String>{if (item.components.isEmpty) id};
      for (final child in item.components) {
        leaves.addAll(add(child.childId, stepId, child.required));
      }
      _checkActivity(item, leaves);
      return leaves;
    }

    for (final root in roots) {
      add(root, null, true);
    }
    return result;
  }
}

enum CriterionKind { discrete, continuous }

enum CriterionMethod { manual, count, measurement }

enum Comparison { atLeast, atMost, equal }

/// Rates use actual elapsed time between observations: a day is 24 hours, a
/// week is seven days, a month is 365.25/12 days, a year is 365.25 days.
enum MeasurementMode {
  latestValue('Latest value', null, ''),
  perDay('Change per day', 1, '/day'),
  perWeek('Change per week', 7, '/week'),
  perMonth('Change per average month', 365.25 / 12, '/month'),
  perYear('Change per average year', 365.25, '/year');

  const MeasurementMode(this.label, this.elapsedDays, this.unitSuffix);
  final String label, unitSuffix;
  final double? elapsedDays;
  bool get isRate => elapsedDays != null;
}

class Measurement {
  const Measurement({required this.at, required this.value, this.note = ''});
  final DateTime at;
  final double value;
  final String note;
  Row toRow() => {'at': stamp(at), 'value': value, 'note': note};
  factory Measurement.fromRow(Row r) => Measurement(
      at: time(r['at']),
      value: (r['value'] as num).toDouble(),
      note: r['note'] as String);
}

class GoalCriterion {
  const GoalCriterion(
      {required this.id,
      required this.title,
      this.kind = CriterionKind.discrete,
      this.method = CriterionMethod.manual,
      this.required = true,
      this.manualProgress,
      this.target,
      this.unit = '',
      this.measurementMode = MeasurementMode.latestValue,
      this.comparison = Comparison.atLeast,
      this.baseline,
      this.taskIds = const [],
      this.goalIds = const [],
      this.observations = const []});
  final String id, title, unit;
  final CriterionKind kind;
  final CriterionMethod method;
  final bool required;
  final double? manualProgress, target, baseline;
  final Comparison comparison;
  final MeasurementMode measurementMode;
  final List<String> taskIds, goalIds;
  final List<Measurement> observations;
  Row toRow() => {
        'id': id,
        'title': title,
        'kind': kind.name,
        'method': method.name,
        'required': required,
        'manualProgress': manualProgress,
        'target': target,
        'unit': unit,
        'measurementMode': measurementMode.name,
        'comparison': comparison.name,
        'baseline': baseline,
        'taskIds': taskIds,
        'goalIds': goalIds,
        'observations': observations.map((m) => m.toRow()).toList()
      };
  factory GoalCriterion.fromRow(Row r) => GoalCriterion(
      id: r['id'] as String,
      title: r['title'] as String,
      kind: CriterionKind.values.byName(r['kind'] as String),
      method: CriterionMethod.values.byName(r['method'] as String),
      required: r['required'] as bool,
      manualProgress: (r['manualProgress'] as num?)?.toDouble(),
      target: (r['target'] as num?)?.toDouble(),
      unit: r['unit'] as String,
      measurementMode: r['measurementMode'] == null
          ? MeasurementMode.latestValue
          : MeasurementMode.values.byName(r['measurementMode'] as String),
      comparison: Comparison.values.byName(r['comparison'] as String),
      baseline: (r['baseline'] as num?)?.toDouble(),
      taskIds: strings(r['taskIds']),
      goalIds: strings(r['goalIds']),
      observations: rows(r['observations']).map(Measurement.fromRow).toList());
}

class Goal {
  const Goal(
      {required this.id,
      required this.title,
      this.description = '',
      this.parentIds = const [],
      this.taskIds = const [],
      this.milestone = false,
      this.targetAt,
      this.criteria = const [],
      this.completed = false});
  final String id, title, description;
  final List<String> parentIds, taskIds;
  final bool milestone, completed;
  final DateTime? targetAt;
  final List<GoalCriterion> criteria;
  Row toRow() => {
        'id': id,
        'title': title,
        'description': description,
        'parentIds': parentIds,
        'taskIds': taskIds,
        'milestone': milestone,
        'targetAt': maybeStamp(targetAt),
        'criteria': criteria.map((c) => c.toRow()).toList(),
        'completed': completed
      };
  factory Goal.fromRow(Row r) => Goal(
      id: r['id'] as String,
      title: r['title'] as String,
      description: r['description'] as String,
      parentIds: strings(r['parentIds']),
      taskIds: strings(r['taskIds']),
      milestone: r['milestone'] as bool,
      targetAt: maybeTime(r['targetAt']),
      criteria: rows(r['criteria']).map(GoalCriterion.fromRow).toList(),
      completed: r['completed'] as bool);
}

class CriterionResult {
  const CriterionResult(
      {this.progress, this.met, this.value, this.count, this.total});
  final double? progress, value; // 0–100; raw value when measured.
  final bool? met;
  final int? count, total;
}

class GoalGraph {
  GoalGraph(Iterable<Goal> goals, Iterable<PilotTask> tasks)
      : goals = {for (final g in goals) g.id: g},
        tasks = {for (final t in tasks) t.id: t};
  final Map<String, Goal> goals;
  final Map<String, PilotTask> tasks;
  Iterable<Goal> children(String id) =>
      goals.values.where((g) => g.parentIds.contains(id));

  Set<String> descendants(String id) {
    final seen = <String>{};
    void visit(String parent) {
      for (final child in children(parent)) {
        if (seen.add(child.id)) visit(child.id);
      }
    }

    visit(id);
    return seen;
  }

  void validate() {
    for (final goal in goals.values) {
      if (goal.title.trim().isEmpty) throw ArgumentError('Enter a goal title.');
      if (goal.parentIds.any((id) => !goals.containsKey(id)) ||
          descendants(goal.id).contains(goal.id)) {
        throw ArgumentError('Unknown or circular parent goal.');
      }
      if (goal.taskIds.any((id) => !tasks.containsKey(id))) {
        throw ArgumentError('Unknown contributing task.');
      }
      final allowedGoals = descendants(goal.id);
      final allowedTasks = {
        ...goal.taskIds,
        for (final child in allowedGoals) ...goals[child]!.taskIds
      };
      for (final criterion in goal.criteria) {
        if (criterion.title.trim().isEmpty ||
            criterion.manualProgress?.isFinite == false ||
            (criterion.manualProgress != null &&
                (criterion.manualProgress! < 0 ||
                    criterion.manualProgress! > 100)) ||
            criterion.target?.isFinite == false ||
            criterion.baseline?.isFinite == false ||
            criterion.observations.any((m) => !m.value.isFinite)) {
          throw ArgumentError('Invalid criterion values.');
        }
        if (criterion.goalIds.any((id) => !allowedGoals.contains(id)) ||
            criterion.taskIds.any((id) => !allowedTasks.contains(id))) {
          throw ArgumentError('Criterion members must contribute to the goal.');
        }
      }
    }
  }

  CriterionResult result(GoalCriterion criterion) {
    switch (criterion.method) {
      case CriterionMethod.manual:
        final progress = criterion.manualProgress;
        return CriterionResult(
            progress: progress, met: progress == null ? null : progress >= 100);
      case CriterionMethod.measurement:
        final measurements = [...criterion.observations]
          ..sort((a, b) => a.at.compareTo(b.at));
        final target = criterion.target;
        if (measurements.isEmpty) {
          return const CriterionResult();
        }
        final latest = measurements.last;
        var value = latest.value;
        final interval = criterion.measurementMode.elapsedDays;
        if (interval != null) {
          if (measurements.length < 2) return const CriterionResult();
          final previous = measurements[measurements.length - 2];
          final milliseconds = latest.at.difference(previous.at).inMilliseconds;
          if (milliseconds <= 0) return const CriterionResult();
          final elapsedDays = milliseconds / Duration.millisecondsPerDay;
          value = (latest.value - previous.value) / elapsedDays * interval;
          if (!value.isFinite) return const CriterionResult();
        }
        if (target == null) return CriterionResult(value: value);
        final met = switch (criterion.comparison) {
          Comparison.atLeast => value >= target,
          Comparison.atMost => value <= target,
          Comparison.equal => value == target,
        };
        final baseline = criterion.baseline;
        final progress = baseline != null && target != baseline
            ? ((value - baseline) / (target - baseline) * 100)
                .clamp(0, 100)
                .toDouble()
            : null;
        return CriterionResult(progress: progress, met: met, value: value);
      case CriterionMethod.count:
        final taskIds = criterion.taskIds.toSet();
        final terminalGoals = <String>{};
        final visited = <String>{};
        void expand(String id) {
          if (!visited.add(id)) return;
          final goal = goals[id]!;
          final childrenList = children(id).toList();
          taskIds.addAll(goal.taskIds);
          if (childrenList.isEmpty && goal.taskIds.isEmpty) {
            terminalGoals.add(id);
          }
          for (final child in childrenList) {
            expand(child.id);
          }
        }
        for (final id in criterion.goalIds) {
          expand(id);
        }
        final total = taskIds.length + terminalGoals.length;
        if (total == 0) return const CriterionResult();
        final done = taskIds
                .where((id) => tasks[id]?.effectiveCompleted == true)
                .length +
            terminalGoals.where((id) => isComplete(goals[id]!)).length;
        return CriterionResult(
            progress: done / total * 100,
            met: done == total,
            count: done,
            total: total);
    }
  }

  bool isComplete(Goal goal) {
    if (goal.criteria.isEmpty) return goal.completed;
    if (goal.criteria.any((c) => c.kind == CriterionKind.continuous)) {
      return false;
    }
    final required = goal.criteria.where((c) => c.required).toList();
    return required.isNotEmpty && required.every((c) => result(c).met == true);
  }
}

class DesiredState {
  const DesiredState(
      {required this.id,
      required this.category,
      this.description = '',
      this.value,
      this.unit = '',
      this.comparison = Comparison.atLeast,
      this.goalId});
  final String id, category, description, unit;
  final String? goalId;
  final double? value;
  final Comparison comparison;
  Row toRow() => {
        'id': id,
        'category': category,
        'description': description,
        'value': value,
        'unit': unit,
        'comparison': comparison.name,
        'goalId': goalId
      };
  factory DesiredState.fromRow(Row r) => DesiredState(
      id: r['id'] as String,
      category: r['category'] as String,
      description: r['description'] as String,
      value: (r['value'] as num?)?.toDouble(),
      unit: r['unit'] as String,
      comparison: Comparison.values.byName(r['comparison'] as String),
      goalId: r['goalId'] as String?);
}

class LifePeriod {
  const LifePeriod(
      {required this.id,
      required this.title,
      required this.start,
      required this.end,
      this.parentId,
      this.goalIds = const [],
      this.desiredStates = const [],
      this.focusIds = const [],
      this.templateIds = const []});
  final String id, title;
  final String? parentId;
  final DateTime start, end;
  final List<String> goalIds, focusIds, templateIds;
  final List<DesiredState> desiredStates;
  Row toRow() => {
        'id': id,
        'title': title,
        'start': stamp(start),
        'end': stamp(end),
        'parentId': parentId,
        'goalIds': goalIds,
        'focusIds': focusIds,
        'templateIds': templateIds,
        'desiredStates': desiredStates.map((s) => s.toRow()).toList()
      };
  factory LifePeriod.fromRow(Row r) => LifePeriod(
      id: r['id'] as String,
      title: r['title'] as String,
      start: time(r['start']),
      end: time(r['end']),
      parentId: r['parentId'] as String?,
      goalIds: strings(r['goalIds']),
      focusIds: strings(r['focusIds']),
      templateIds: strings(r['templateIds']),
      desiredStates:
          rows(r['desiredStates']).map(DesiredState.fromRow).toList());
}

enum FocusKind {
  goal,
  task,
  activity,
  action,
  category,
  principle,
  mindset,
  note,
  strategy,
  belief
}

class FocusRule {
  const FocusRule({required this.kind, required this.ref, this.include = true});
  final FocusKind kind;
  final String ref;
  final bool include;
  String get key => '${kind.name}:$ref';
  Row toRow() => {'kind': kind.name, 'ref': ref, 'include': include};
  factory FocusRule.fromRow(Row r) => FocusRule(
      kind: FocusKind.values.byName(r['kind'] as String),
      ref: r['ref'] as String,
      include: r['include'] as bool);
}

class FocusList {
  const FocusList(
      {required this.id,
      required this.title,
      required this.start,
      required this.end,
      this.items = const []});
  final String id, title;
  final DateTime start, end;
  final List<FocusRule> items;
  Row toRow() => {
        'id': id,
        'title': title,
        'start': stamp(start),
        'end': stamp(end),
        'items': items.map((r) => r.toRow()).toList()
      };
  factory FocusList.fromRow(Row r) => FocusList(
      id: r['id'] as String,
      title: r['title'] as String,
      start: time(r['start']),
      end: time(r['end']),
      items: rows(r['items']).map(FocusRule.fromRow).toList());
}

class FocusResult {
  const FocusResult(
      {required this.included, required this.excluded, required this.sources});
  final Set<String> included, excluded;
  final Map<String, List<String>> sources;
}

FocusResult resolveFocus(
    DateTime at, Iterable<FocusList> lists, GoalGraph goals, WorkGraph work) {
  final included = <String>{}, excluded = <String>{};
  final sources = <String, List<String>>{};
  Set<String> expand(FocusRule rule) {
    final keys = <String>{rule.key};
    void goal(String id) {
      if (!keys.add('goal:$id') && id != rule.ref) return;
      final current = goals.goals[id];
      if (current == null) return;
      keys.addAll(current.taskIds.map((id) => 'task:$id'));
      for (final child in goals.children(id)) {
        goal(child.id);
      }
    }

    void definition(String id) {
      final current = work.items[id];
      if (current == null) return;
      // Reusable objects without a declared type use the activity slot in
      // the existing selector until they are classified.
      final kind =
          current.kind == WorkKind.undefined ? WorkKind.activity : current.kind;
      final key = '${kind.name}:$id';
      if (!keys.add(key) && id != rule.ref) return;
      for (final child in current.components) {
        definition(child.childId);
      }
      for (final task in goals.tasks.values) {
        if (task.steps.any((s) => s.sourceId == id)) {
          keys.add('task:${task.id}');
        }
      }
    }

    switch (rule.kind) {
      case FocusKind.goal:
        goal(rule.ref);
      case FocusKind.activity:
      case FocusKind.action:
        definition(rule.ref);
      case FocusKind.category:
        keys.addAll(goals.tasks.values
            .where((task) => task.category == rule.ref)
            .map((task) => 'task:${task.id}'));
      default:
        break;
    }
    return keys;
  }

  for (final list in lists
      .where((list) => !at.isBefore(list.start) && at.isBefore(list.end))) {
    for (final rule in list.items) {
      final keys = expand(rule);
      (rule.include ? included : excluded).addAll(keys);
      for (final key in keys) {
        sources
            .putIfAbsent(key, () => [])
            .add('${list.title} (${rule.include ? 'include' : 'exclude'})');
      }
    }
  }
  included.removeAll(excluded);
  return FocusResult(included: included, excluded: excluded, sources: sources);
}
