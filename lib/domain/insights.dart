import 'pilot_store.dart';
import 'planning.dart';
import 'review.dart';

enum ActivityOutcome {
  productive,
  neutral,
  distracted,
  detrimental,
  unknownMixed
}

enum InsightContribution { direct, neutral, regression, unknown, mixed }

enum InsightGrouping { day, category, tag, entity }

enum InsightMetric {
  elapsed,
  productive,
  neutral,
  distracted,
  detrimental,
  unknownMixed,
  nonproductive,
  unproductive,
  active,
  breakTime,
  physical,
  mental,
  stress,
  sleep;

  bool get isRating => this == physical || this == mental || this == stress;
  bool get isLogMetric => index <= unproductive.index;
  double get unitScale =>
      isRating ? 1 : Duration.microsecondsPerHour.toDouble();
}

class InsightPeriod {
  InsightPeriod(DateTime start, DateTime end)
      : start = start.toLocal(),
        end = end.toLocal() {
    if (!end.isAfter(start)) throw ArgumentError('End must follow start.');
  }
  final DateTime start, end;

  bool contains(DateTime value) =>
      !value.isBefore(start) && value.isBefore(end);
  bool overlaps(DateTime from, DateTime to) =>
      from.isBefore(end) && to.isAfter(start);
}

class InsightSpan {
  const InsightSpan(this.start, this.end);
  final DateTime start, end;
}

/// Adapter for closed sleep sessions supplied by the tracking store.
class InsightSleep {
  const InsightSleep(
      {required this.bedtime,
      this.wakeAt,
      this.interruptions = const [],
      this.canceled = false});
  final DateTime bedtime;
  final DateTime? wakeAt;
  final List<InsightSpan> interruptions;
  final bool canceled;
  Duration? get duration {
    final wake = wakeAt;
    if (canceled || wake == null || !wake.isAfter(bedtime)) return null;
    return wake.difference(bedtime) -
        _union(interruptions, InsightPeriod(bedtime, wake));
  }
}

class InsightBucket {
  Duration elapsed = Duration.zero;
  final outcomes = <ActivityOutcome, Duration>{};
  final adherence = <Adherence, Duration>{};
  final contribution = <InsightContribution, Duration>{};

  Duration _outcome(ActivityOutcome key) => outcomes[key] ?? Duration.zero;

  Duration duration(InsightMetric metric) => switch (metric) {
        InsightMetric.elapsed => elapsed,
        InsightMetric.productive => _outcome(ActivityOutcome.productive),
        InsightMetric.neutral => _outcome(ActivityOutcome.neutral),
        InsightMetric.distracted => _outcome(ActivityOutcome.distracted),
        InsightMetric.detrimental => _outcome(ActivityOutcome.detrimental),
        InsightMetric.unknownMixed => _outcome(ActivityOutcome.unknownMixed),
        InsightMetric.nonproductive => _outcome(ActivityOutcome.neutral) +
            _outcome(ActivityOutcome.distracted) +
            _outcome(ActivityOutcome.detrimental),
        InsightMetric.unproductive => _outcome(ActivityOutcome.distracted) +
            _outcome(ActivityOutcome.detrimental),
        _ => throw ArgumentError('Use a session or state metric.'),
      };

  void _add(Duration duration, Iterable<_Evidence> evidence) {
    final contributions = evidence.map((e) => e.contribution).toSet();
    final adherences = evidence.map((e) => e.adherence).toSet();
    final outcomesHere =
        evidence.map((e) => _classify(e.contribution, e.adherence)).toSet();
    final goal = contributions.length == 1
        ? contributions.single
        : InsightContribution.mixed;
    final aligned =
        adherences.length == 1 ? adherences.single : Adherence.mixed;
    final outcome = outcomesHere.length == 1
        ? outcomesHere.single
        : ActivityOutcome.unknownMixed;
    elapsed += duration;
    outcomes.update(outcome, (v) => v + duration, ifAbsent: () => duration);
    adherence.update(aligned, (v) => v + duration, ifAbsent: () => duration);
    contribution.update(goal, (v) => v + duration, ifAbsent: () => duration);
  }
}

typedef InsightGroup = ({String id, String label});

class InsightPoint {
  const InsightPoint(this.label, this.value, {this.id = '', this.count});
  final String label, id;
  final double? value;
  final int? count;
}

class InsightReport {
  InsightReport(
      this.period,
      this.total,
      this.activityTime,
      this.approximateEntries,
      this.groups,
      this.sessions,
      this.samples,
      this.sleepSessions);
  final InsightPeriod period;
  final InsightBucket total;
  final Duration activityTime;
  final int approximateEntries;
  final Map<InsightGrouping, Map<InsightGroup, InsightBucket>> groups;
  final List<PilotSession> sessions;
  final List<StateSample> samples;
  final List<InsightSleep> sleepSessions;

  List<InsightPoint> series(InsightMetric metric, InsightGrouping grouping) {
    if (metric.isLogMetric) {
      final points = (groups[grouping] ?? {})
          .entries
          .map((entry) => InsightPoint(entry.key.label,
              entry.value.duration(metric).inMicroseconds / metric.unitScale,
              id: entry.key.id))
          .toList();
      if (grouping != InsightGrouping.day) {
        points.sort((a, b) => b.value!.compareTo(a.value!));
      } else {
        final byDate = {for (final p in points) p.id: p};
        return [
          for (final day in _days(period))
            byDate[_date(day.start)] ??
                InsightPoint(_date(day.start), 0, id: _date(day.start))
        ];
      }
      return points;
    }
    if (grouping != InsightGrouping.day) {
      throw ArgumentError('This metric is available by day.');
    }
    return [for (final day in _days(period)) _dailyPoint(metric, day)];
  }

  InsightPoint _dailyPoint(InsightMetric metric, InsightPeriod day) {
    final label = _date(day.start);
    if (metric.isRating) {
      final values = samples
          .where((s) => day.contains(s.at))
          .map((s) => switch (metric) {
                InsightMetric.physical => s.physical,
                InsightMetric.mental => s.mental,
                _ => s.stress,
              })
          .whereType<int>()
          .toList();
      return InsightPoint(
          label,
          values.isEmpty
              ? null
              : values.reduce((a, b) => a + b) / values.length,
          id: label,
          count: values.length);
    }
    if (metric == InsightMetric.sleep) {
      // A completed sleep is attributed to its wake date. Missing nights are
      // missing data, even if there are other activity records on that date.
      final observed = sleepSessions
          .where((s) => s.wakeAt != null && day.contains(s.wakeAt!))
          .map((s) => s.duration)
          .whereType<Duration>()
          .toList();
      return InsightPoint(
          label,
          observed.isEmpty
              ? null
              : observed.fold(Duration.zero, (a, b) => a + b).inMicroseconds /
                  metric.unitScale,
          id: label,
          count: observed.length);
    }
    final duration = sessionDuration(metric, day);
    return InsightPoint(label, duration.inMicroseconds / metric.unitScale,
        id: label);
  }

  Duration sessionDuration(InsightMetric metric, [InsightPeriod? within]) {
    final mode = switch (metric) {
      InsightMetric.active => 'active',
      InsightMetric.breakTime => 'break',
      _ => throw ArgumentError('Use an active or break metric.'),
    };
    return _sessionUnion(within ?? period, mode) - sessionOverlap(within);
  }

  Duration _sessionUnion(InsightPeriod within, [String? mode]) => _union(
      sessions
          .where((s) =>
              (mode == null || s.mode == mode) &&
              s.endedAt != null &&
              (s.mode == 'active' || s.mode == 'break'))
          .map((s) => InsightSpan(s.startedAt, s.endedAt!)),
      within);

  Duration sessionOverlap([InsightPeriod? within]) {
    final range = within ?? period;
    return _sessionUnion(range, 'active') +
        _sessionUnion(range, 'break') -
        _sessionUnion(range);
  }
}

class _Evidence {
  const _Evidence(this.adherence, this.contribution, this.groups);
  final Adherence adherence;
  final InsightContribution contribution;
  final Map<InsightGrouping, Set<InsightGroup>> groups;
}

ActivityOutcome _classify(
        InsightContribution contribution, Adherence adherence) =>
    switch (contribution) {
      InsightContribution.direct => ActivityOutcome.productive,
      InsightContribution.regression => ActivityOutcome.detrimental,
      InsightContribution.neutral when adherence == Adherence.aligned =>
        ActivityOutcome.neutral,
      InsightContribution.neutral when adherence == Adherence.deviation =>
        ActivityOutcome.distracted,
      _ => ActivityOutcome.unknownMixed,
    };

InsightContribution _contribution(
    ReviewSegment? segment, LogAssessment? assessment) {
  final values =
      {...?segment?.goalEffects, ...?assessment?.goalOverrides}.values.toSet();
  if (values.isEmpty) return InsightContribution.unknown;
  if (values.contains(Contribution.direct) &&
      values.contains(Contribution.regression)) {
    return InsightContribution.mixed;
  }
  if (values.contains(Contribution.regression)) {
    return InsightContribution.regression;
  }
  if (values.contains(Contribution.direct)) return InsightContribution.direct;
  if (values.contains(Contribution.unknown)) return InsightContribution.unknown;
  return InsightContribution.neutral;
}

DateTime _max(DateTime a, DateTime b) => a.isAfter(b) ? a : b;
DateTime _min(DateTime a, DateTime b) => a.isBefore(b) ? a : b;
String _date(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

Iterable<InsightPeriod> _days(InsightPeriod period) sync* {
  var start = period.start.toLocal();
  while (start.isBefore(period.end)) {
    final next = DateTime(start.year, start.month, start.day + 1);
    final end = _min(next, period.end);
    yield InsightPeriod(start, end);
    start = end;
  }
}

Duration _union(Iterable<InsightSpan> spans, InsightPeriod period) {
  final clipped = spans
      .where((s) => period.overlaps(s.start, s.end))
      .map((s) =>
          InsightSpan(_max(period.start, s.start), _min(period.end, s.end)))
      .where((s) => s.end.isAfter(s.start))
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));
  var end = period.start;
  var result = Duration.zero;
  for (final span in clipped) {
    final start = _max(end, span.start);
    if (span.end.isAfter(start)) {
      result += span.end.difference(start);
      end = span.end;
    }
  }
  return result;
}

String insightCategory(PilotTask? task) =>
    task == null || task.category.trim().isEmpty
        ? 'Uncategorized'
        : task.category.trim();

/// Sweep actual logged intervals. Every elapsed time slice appears once in
/// totals. A group is independently unioned, so different groups may overlap.
InsightReport calculateInsights(
    {required InsightPeriod period,
    required List<PilotLog> logs,
    required List<PilotTask> tasks,
    required List<LogAssessment> assessments,
    List<WorkDefinition> definitions = const [],
    String? Function(PilotLog)? definitionForLog,
    List<PilotSession> sessions = const [],
    List<StateSample> samples = const [],
    List<PilotCheckIn> checkIns = const [],
    List<InsightSleep> sleepSessions = const [],
    String? category}) {
  final taskById = {for (final t in tasks) t.id: t};
  final definitionById = {for (final d in definitions) d.id: d};
  final assessmentsById = {for (final a in assessments) a.logId: a};
  var activityTime = Duration.zero;
  var approximate = 0;
  final startEvents = <DateTime, List<_Evidence>>{};
  final endEvents = <DateTime, List<_Evidence>>{};
  final boundaries = <DateTime>{
    for (final day in _days(period)) ...[day.start, day.end]
  };
  for (final log in logs) {
    final task = taskById[log.taskId];
    final key = insightCategory(task);
    if ((category != null && key != category) ||
        !period.overlaps(log.start, log.latestEnd ?? log.end)) continue;
    if ((log.latestStart != null &&
            !log.start.isAtSameMomentAs(log.latestStart!)) ||
        (log.latestEnd != null && !log.end.isAtSameMomentAs(log.latestEnd!))) {
      approximate++;
      continue;
    }
    final from = _max(log.start, period.start), to = _min(log.end, period.end);
    if (!to.isAfter(from)) continue;
    activityTime += to.difference(from);
    final definition = definitionById[definitionForLog?.call(log)];
    final groups = <InsightGrouping, Set<InsightGroup>>{
      InsightGrouping.category: {(id: key, label: key)},
      InsightGrouping.tag: task == null || task.tags.isEmpty
          ? {(id: 'untagged', label: 'Untagged')}
          : {for (final tag in task.tags) (id: 'tag:$tag', label: tag)},
      InsightGrouping.entity: {
        if (task != null)
          (id: 'task:${task.id}', label: '${task.title} (task)'),
        if (definition != null)
          (
            id: 'definition:${definition.id}',
            label: '${definition.title} (${definition.kind.name})'
          ),
        if (task == null && definition == null)
          (id: 'unlinked:${log.title}', label: '${log.title} (unlinked)'),
      },
    };
    final assessment = assessmentsById[log.id];
    void add(DateTime start, DateTime end, ReviewSegment? segment) {
      final a = _max(from, start).toLocal(), b = _min(to, end).toLocal();
      if (!b.isAfter(a)) return;
      final evidence = _Evidence(
          assessment?.override ?? segment?.adherence ?? Adherence.unknown,
          _contribution(segment, assessment),
          groups);
      (startEvents[a] ??= []).add(evidence);
      (endEvents[b] ??= []).add(evidence);
      boundaries
        ..add(a)
        ..add(b);
    }

    final segments = [...?assessment?.segments]
      ..sort((a, b) => a.start.compareTo(b.start));
    var covered = from;
    for (final segment in segments) {
      if (segment.start.isAfter(covered)) add(covered, segment.start, null);
      add(segment.start, segment.end, segment);
      covered = _max(covered, segment.end);
    }
    if (to.isAfter(covered)) add(covered, to, null);
  }
  final total = InsightBucket();
  final groups = {
    for (final key in InsightGrouping.values)
      key: <InsightGroup, InsightBucket>{}
  };
  final ordered = boundaries.toList()..sort();
  final active = <_Evidence>{};
  for (var i = 0; i + 1 < ordered.length; i++) {
    final start = ordered[i], end = ordered[i + 1];
    active.removeAll(endEvents[start] ?? []);
    active.addAll(startEvents[start] ?? []);
    if (active.isEmpty) continue;
    final duration = end.difference(start);
    total._add(duration, active);
    final date = _date(start.toLocal());
    (groups[InsightGrouping.day]!
            .putIfAbsent((id: date, label: date), InsightBucket.new))
        ._add(duration, active);
    for (final grouping in [
      InsightGrouping.category,
      InsightGrouping.tag,
      InsightGrouping.entity
    ]) {
      final memberships = <InsightGroup, List<_Evidence>>{};
      for (final item in active) {
        for (final group in item.groups[grouping]!) {
          (memberships[group] ??= []).add(item);
        }
      }
      for (final entry in memberships.entries) {
        groups[grouping]!
            .putIfAbsent(entry.key, InsightBucket.new)
            ._add(duration, entry.value);
      }
    }
  }
  final combinedSamples = [
    ...samples,
    for (final checkIn in checkIns.where((c) => c.submitted))
      StateSample(
          id: 'check-in:${checkIn.id}',
          at: checkIn.createdAt,
          physical: checkIn.physicalEnergy,
          mental: checkIn.mentalEnergy,
          stress: checkIn.stress),
  ].where((s) => period.contains(s.at)).toList()
    ..sort((a, b) => a.at.compareTo(b.at));
  return InsightReport(period, total, activityTime, approximate, groups,
      sessions, combinedSamples, sleepSessions);
}

/// Spreadsheet-safe quoted CSV. Untrusted labels beginning with formula
/// operators are prefixed with an apostrophe before quoting.
String insightCsv(InsightMetric metric, List<InsightPoint> points,
    {InsightPeriod? period, InsightGrouping? grouping, String? category}) {
  String cell(String value) {
    final text = RegExp(r'^\s*[=+@\-]').hasMatch(value) ? "'$value" : value;
    return '"${text.replaceAll('"', '""')}"';
  }

  return [
    'group,id,metric,unit,value,samples,grouping,category,period_start,period_end_exclusive',
    for (final p in points)
      '${cell(p.label)},${cell(p.id)},${metric.name},${metric.isRating ? 'rating_0_10' : 'hours'},${p.value?.toStringAsFixed(4) ?? ''},${p.count ?? ''},${grouping?.name ?? ''},${cell(category ?? '')},${period?.start.toIso8601String() ?? ''},${period?.end.toIso8601String() ?? ''}',
  ].join('\r\n');
}
