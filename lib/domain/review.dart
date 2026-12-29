import 'pilot_store.dart';
import 'planning.dart';
import 'day_plan.dart';
import 'organization.dart';

enum Adherence { aligned, deviation, unknown, mixed }

enum Contribution { direct, neutral, regression, unknown }

enum DeviationMode { immediate, checkIn, off }

class ReviewSettings {
  const ReviewSettings(
      {this.mode = DeviationMode.immediate,
      this.breakTaskIds = const [],
      this.breakCategories = const []});
  final DeviationMode mode;
  final List<String> breakTaskIds, breakCategories;
  Row toRow() => {
        'mode': mode.name,
        'breakTaskIds': breakTaskIds,
        'breakCategories': breakCategories
      };
  factory ReviewSettings.fromRow(Row r) => ReviewSettings(
      mode: DeviationMode.values.byName(r['mode'] as String),
      breakTaskIds: strings(r['breakTaskIds']),
      breakCategories: strings(r['breakCategories']));
}

class ReviewSegment {
  const ReviewSegment(
      {required this.start,
      required this.end,
      required this.adherence,
      required this.reason,
      this.blockIds = const [],
      this.goalEffects = const {},
      this.focusWarning = false});
  final DateTime start, end;
  final Adherence adherence;
  final String reason;
  final List<String> blockIds;
  final Map<String, Contribution> goalEffects;
  final bool focusWarning;
  bool get needsReview => adherence == Adherence.deviation || focusWarning;
  Row toRow() => {
        'start': stamp(start),
        'end': stamp(end),
        'adherence': adherence.name,
        'reason': reason,
        'blockIds': blockIds,
        'goalEffects': goalEffects.map((k, v) => MapEntry(k, v.name)),
        'focusWarning': focusWarning
      };
  factory ReviewSegment.fromRow(Row r) => ReviewSegment(
      start: time(r['start']),
      end: time(r['end']),
      adherence: Adherence.values.byName(r['adherence'] as String),
      reason: r['reason'] as String,
      blockIds: strings(r['blockIds']),
      goalEffects: (r['goalEffects'] as Map).map((k, v) =>
          MapEntry(k as String, Contribution.values.byName(v as String))),
      focusWarning: r['focusWarning'] as bool);
}

class LogAssessment {
  const LogAssessment(
      {required this.logId,
      required this.fingerprint,
      required this.createdAt,
      required this.segments,
      this.reviewed = false,
      this.override,
      this.reason = '',
      this.goalOverrides = const {}});
  final String logId, fingerprint, reason;
  final DateTime createdAt;
  final List<ReviewSegment> segments;
  final bool reviewed;
  final Adherence? override;
  final Map<String, Contribution> goalOverrides;
  bool get needsReview =>
      !reviewed && override == null && segments.any((s) => s.needsReview);
  Row toRow() => {
        'logId': logId,
        'fingerprint': fingerprint,
        'createdAt': stamp(createdAt),
        'segments': segments.map((s) => s.toRow()).toList(),
        'reviewed': reviewed,
        'override': override?.name,
        'reason': reason,
        'goalOverrides': goalOverrides.map((k, v) => MapEntry(k, v.name))
      };
  factory LogAssessment.fromRow(Row r) => LogAssessment(
      logId: r['logId'] as String,
      fingerprint: r['fingerprint'] as String,
      createdAt: time(r['createdAt']),
      segments: rows(r['segments']).map(ReviewSegment.fromRow).toList(),
      reviewed: r['reviewed'] as bool,
      override: r['override'] == null
          ? null
          : Adherence.values.byName(r['override'] as String),
      reason: r['reason'] as String,
      goalOverrides: (r['goalOverrides'] as Map).map((k, v) =>
          MapEntry(k as String, Contribution.values.byName(v as String))));
}

class StateSample {
  const StateSample(
      {required this.id,
      required this.at,
      this.physical,
      this.mental,
      this.stress,
      this.reason = '',
      this.notes = ''});
  final String id, reason, notes;
  final DateTime at;
  final int? physical, mental, stress;
  Row toRow() => {
        'id': id,
        'at': stamp(at),
        'physical': physical,
        'mental': mental,
        'stress': stress,
        'reason': reason,
        'notes': notes
      };
  factory StateSample.fromRow(Row r) => StateSample(
      id: r['id'] as String,
      at: time(r['at']),
      physical: r['physical'] as int?,
      mental: r['mental'] as int?,
      stress: r['stress'] as int?,
      reason: r['reason'] as String,
      notes: r['notes'] as String);
}

bool _overlap(DateTime a, DateTime b, DateTime c, DateTime d) =>
    a.isBefore(d) && c.isBefore(b);
bool _exact(DateTime instant, DateTime? latest) =>
    latest == null || instant.isAtSameMomentAs(latest);

/// Assessment treats uncertain time as unknown. A known simultaneous match wins
/// over other scheduled blocks, while explicit Focus exclusion remains visible.
List<ReviewSegment> assessLog(PilotLog log,
    {required List<PilotBlock> blocks,
    required List<PilotTask> tasks,
    required List<Goal> goals,
    required List<WorkDefinition> definitions,
    required List<FocusList> focusLists,
    OrganizationSnapshot? organization,
    required ReviewSettings settings}) {
  final graph = GoalGraph(goals, tasks);
  final task = graph.tasks[log.taskId];
  final work = WorkGraph(definitions);
  final focusById = {for (final f in focusLists) f.id: f};
  final allowedLeaves = <String, Set<String>>{};
  final definition = work.items[log.definitionId];
  final ref = task != null
      ? ObjectRef(OrganizationKind.task, task.id)
      : definition == null
          ? null
          : ObjectRef(
              definition.kind == WorkKind.action
                  ? OrganizationKind.action
                  : OrganizationKind.activity,
              definition.id);
  final categoryPaths = <String>{};
  if (organization != null && ref != null) {
    var category = organization.assignedCategory(ref);
    final seen = <String>{};
    final categories = {for (final c in organization.categories) c.id: c};
    while (category != null && seen.add(category.id)) {
      categoryPaths.add(organization.categoryPath(category.id));
      category = categories[category.parentId];
    }
  }
  final focusKey = task != null
      ? 'task:${task.id}'
      : definition != null
          ? '${definition.kind == WorkKind.undefined ? 'activity' : definition.kind.name}:${definition.id}'
          : null;
  final associatedGoals = <String>{};
  void ancestors(String id) {
    if (!associatedGoals.add(id)) return;
    for (final parent in graph.goals[id]?.parentIds ?? const <String>[]) {
      ancestors(parent);
    }
  }

  if (task != null) {
    for (final goal in goals.where((g) => g.taskIds.contains(task.id))) {
      ancestors(goal.id);
    }
  }
  final effects = {
    for (final goal in goals)
      goal.id: task == null
          ? Contribution.unknown
          : associatedGoals.contains(goal.id)
              ? Contribution.direct
              : Contribution.neutral
  };
  if (!_exact(log.start, log.latestStart) || !_exact(log.end, log.latestEnd)) {
    return [
      ReviewSegment(
          start: log.start,
          end: log.latestEnd ?? log.end,
          adherence: Adherence.unknown,
          reason: 'Approximate timestamps; schedule match is uncertain.',
          goalEffects: effects)
    ];
  }
  final relevant = blocks
      .where((b) => _overlap(log.start, log.end, b.start, b.latestEnd ?? b.end))
      .toList();
  final boundaries = {
    log.start.millisecondsSinceEpoch,
    log.end.millisecondsSinceEpoch
  };
  void boundary(DateTime at) {
    if (at.isAfter(log.start) && at.isBefore(log.end)) {
      boundaries.add(stamp(at));
    }
  }

  for (final b in relevant) {
    boundary(b.start);
    boundary(b.end);
    if (b.latestStart != null) boundary(b.latestStart!);
    if (b.latestEnd != null) boundary(b.latestEnd!);
  }
  for (final f in focusLists) {
    boundary(f.start);
    boundary(f.end);
  }
  final ordered = boundaries.toList()..sort();
  final reviews = <ReviewSegment>[];
  for (var i = 0; i + 1 < ordered.length; i++) {
    final start = time(ordered[i]), end = time(ordered[i + 1]);
    final current = relevant
        .where((b) => _overlap(start, end, b.start, b.latestEnd ?? b.end))
        .toList();
    bool permitted(PilotBlock b) {
      if (b.permits(task)) return true;
      if (!b.id.startsWith('plan:')) return false;
      // A schedule block can have an explicit selection or a bank left open
      // until Today. Expand the latter at each focus-list time boundary.
      if (definition != null && b.allowedTaskIds.contains(definition.id)) {
        return true;
      }
      if (b.allowedCategories.any(categoryPaths.contains)) return true;
      for (final rule in b.allowedCategories) {
        if (rule == '*' &&
            task != null &&
            !task.archived &&
            !task.effectiveCompleted) return true;
        if (rule.startsWith('activity:') && definition != null) {
          final root = rule.substring('activity:'.length);
          if (work.items.containsKey(root) &&
              allowedLeaves
                  .putIfAbsent(root, () => work.leafIds(root))
                  .contains(definition.id)) {
            return true;
          }
        }
        if (rule.startsWith('focus:') && focusKey != null) {
          final list = focusById[rule.substring('focus:'.length)];
          if (list != null &&
              resolveFocus(start, [list], graph, work)
                  .included
                  .contains(focusKey)) {
            return true;
          }
        }
      }
      return false;
    }

    final matching = current.where(permitted).toList();
    final exactMatches = matching
        .where((b) =>
            !start.isBefore(b.latestStart ?? b.start) && !end.isAfter(b.end))
        .toList();
    final uncertain = current.any(
        (b) => !_exact(b.start, b.latestStart) || !_exact(b.end, b.latestEnd));
    final possibleMatch = matching.isNotEmpty;
    final explicitAllowance = exactMatches.any((b) => b.hasExplicitAllowance);
    Adherence adherence;
    String reason;
    final breakMode = log.context == 'break';
    if (exactMatches.any((b) => b.id.startsWith('plan:'))) {
      adherence = Adherence.aligned;
      reason =
          'Matches ${exactMatches.firstWhere((b) => b.id.startsWith('plan:')).contextLabel}.';
    } else if (breakMode && task != null) {
      final hasRules = settings.breakTaskIds.isNotEmpty ||
          settings.breakCategories.isNotEmpty;
      final allowed = settings.breakTaskIds.contains(task.id) ||
          settings.breakCategories.contains(task.category);
      adherence = allowed
          ? Adherence.aligned
          : hasRules
              ? Adherence.deviation
              : Adherence.unknown;
      reason = allowed
          ? 'Approved break activity.'
          : hasRules
              ? 'Task is outside the Break List.'
              : 'No Break List configured.';
    } else if (breakMode) {
      adherence = Adherence.unknown;
      reason = 'No linked task. Add a task to evaluate the Break List.';
    } else if (exactMatches.isNotEmpty) {
      adherence = Adherence.aligned;
      final contexts =
          exactMatches.map((b) => b.contextLabel).toSet().join(', ');
      reason = explicitAllowance
          ? 'Permitted by scheduled activity policy: $contexts.'
          : 'Matches scheduled block: $contexts.';
    } else if (task == null &&
        (definition == null ||
            !current.any((block) =>
                block.id.startsWith('plan:') && block.hasExplicitAllowance))) {
      adherence = Adherence.unknown;
      reason = definition == null
          ? 'No linked task. Add a task to evaluate.'
          : 'The schedule has no rule for this linked definition.';
    } else if (uncertain &&
        (possibleMatch ||
            current.every((b) =>
                !_exact(b.start, b.latestStart) ||
                !_exact(b.end, b.latestEnd)))) {
      adherence = Adherence.unknown;
      reason = 'A flexible block may apply.';
    } else if (current.isNotEmpty) {
      adherence = Adherence.deviation;
      reason = definition == null
          ? 'Different task scheduled.'
          : 'The block lists a different activity.';
    } else {
      adherence = Adherence.unknown;
      reason = 'No schedule block covers this time.';
    }
    final activeLists = focusLists
        .where((f) => !start.isBefore(f.start) && start.isBefore(f.end))
        .toList();
    final focus = resolveFocus(start, activeLists, graph, work);
    final focusWarning = !breakMode &&
        !explicitAllowance &&
        focusKey != null &&
        activeLists.isNotEmpty &&
        !focus.included.contains(focusKey);
    if (focusWarning) {
      final origin = focus.sources[focusKey]?.join(', ') ??
          activeLists.map((f) => f.title).join(', ');
      reason += '/ Focus warning: $origin.';
    }
    reviews.add(ReviewSegment(
        start: start,
        end: end,
        adherence: adherence,
        reason: reason,
        blockIds: current.map((b) => b.id).toList(),
        goalEffects: effects,
        focusWarning: focusWarning));
  }
  return reviews;
}

class ReviewTotals {
  const ReviewTotals(
      {required this.elapsed,
      required this.activityTime,
      this.work = Duration.zero,
      required this.byAdherence,
      required this.byCategory,
      required this.approximateEntries});
  final Duration elapsed, activityTime, work;
  final Map<Adherence, Duration> byAdherence;
  final Map<String, Duration> byCategory;
  final int approximateEntries;
}

ReviewTotals reviewTotals(DateTime start, DateTime end, List<PilotLog> logs,
    List<LogAssessment> assessments, List<PilotTask> tasks,
    {WorkIndex? workIndex}) {
  final byId = {for (final a in assessments) a.logId: a};
  final tasksById = {for (final t in tasks) t.id: t};
  final intervals = <({DateTime start, DateTime end, Adherence adherence})>[];
  final boundaries = <int>{};
  final byCategory = <String, Duration>{};
  var activity = Duration.zero;
  var approximate = 0;
  for (final log in logs
      .where((l) => _overlap(start, end, l.start, l.latestEnd ?? l.end))) {
    if (!_exact(log.start, log.latestStart) ||
        !_exact(log.end, log.latestEnd)) {
      approximate++;
      continue;
    }
    final a = log.start.isBefore(start) ? start : log.start;
    final b = log.end.isAfter(end) ? end : log.end;
    final duration = b.difference(a);
    if (duration <= Duration.zero) continue;
    activity += duration;
    final category = tasksById[log.taskId]?.category.trim();
    final key =
        category == null || category.isEmpty ? 'Uncategorized' : category;
    byCategory[key] = (byCategory[key] ?? Duration.zero) + duration;
    final review = byId[log.id];
    final segments = review?.segments ??
        [
          ReviewSegment(
              start: a,
              end: b,
              adherence: Adherence.unknown,
              reason: 'Not assessed.')
        ];
    for (final segment in segments) {
      final left = segment.start.isBefore(a) ? a : segment.start;
      final right = segment.end.isAfter(b) ? b : segment.end;
      if (!right.isAfter(left)) continue;
      intervals.add((
        start: left,
        end: right,
        adherence: review?.override ?? segment.adherence
      ));
      boundaries
        ..add(stamp(left))
        ..add(stamp(right));
    }
  }
  final ordered = boundaries.toList()..sort();
  final totals = <Adherence, Duration>{};
  var elapsed = Duration.zero;
  for (var i = 0; i + 1 < ordered.length; i++) {
    final a = time(ordered[i]), b = time(ordered[i + 1]);
    final overlapping = intervals
        .where((s) => _overlap(a, b, s.start, s.end))
        .map((s) => s.adherence)
        .toSet();
    if (overlapping.isEmpty) continue;
    final key = overlapping.length == 1 ? overlapping.single : Adherence.mixed;
    final duration = b.difference(a);
    elapsed += duration;
    totals[key] = (totals[key] ?? Duration.zero) + duration;
  }
  return ReviewTotals(
      elapsed: elapsed,
      work: workIndex?.total(logs, start, end) ?? Duration.zero,
      activityTime: activity,
      byAdherence: totals,
      byCategory: byCategory,
      approximateEntries: approximate);
}
