import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../data/planning_store.dart';
import '../data/review_store.dart';
import '../domain/day_plan.dart';
import '../domain/insights.dart';
import '../data/sqlite_pilot_store.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/planning.dart';
import '../domain/review.dart';
import '../domain/organization.dart';

enum _Chart { bars, line, table }

class InsightsHome extends StatefulWidget {
  const InsightsHome(
      {super.key,
      required this.store,
      required this.pilot,
      required this.planning,
      this.loadSleep,
      this.loadOrganization,
      this.definitionForLog});
  final ReviewStore store;
  final PilotStore pilot;
  final PlanningStore planning;
  final Future<List<InsightSleep>> Function()? loadSleep;
  final Future<OrganizationSnapshot> Function()? loadOrganization;
  final String? Function(PilotLog)? definitionForLog;

  @override
  State<InsightsHome> createState() => _InsightsHomeState();
}

class _InsightsHomeState extends State<InsightsHome> {
  static const _exportChannel = MethodChannel('tms/backup');
  final _chartKey = GlobalKey();
  final _subscriptions = <StreamSubscription<void>>[];
  late InsightPeriod _period;
  WorkIndex? _work;
  List<PilotLog> _logs = [];
  List<PilotTask> _tasks = [];
  List<PilotSession> _sessions = [];
  List<LogAssessment> _assessments = [];
  List<StateSample> _samples = [];
  List<PilotCheckIn> _checkIns = [];
  List<WorkDefinition> _definitions = [];
  List<InsightSleep> _sleep = [];
  OrganizationSnapshot? _organization;
  InsightReport? _report;
  InsightMetric _metric = InsightMetric.elapsed;
  InsightMetric? _comparison;
  InsightGrouping _grouping = InsightGrouping.day;
  _Chart _chart = _Chart.bars;
  String? _category, _error;
  int _revision = 0;
  bool _loading = true, _exporting = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _period = InsightPeriod(DateTime(now.year, now.month, now.day - 6),
        DateTime(now.year, now.month, now.day + 1));
    for (final source in [
      widget.pilot.changes,
      widget.store.changes,
      widget.planning.changes
    ]) {
      _subscriptions.add(source.listen((_) => _refresh()));
    }
    _refresh();
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    final period = _period;
    try {
      final source = widget.pilot;
      final bounded = source is DayLogQuery ? source as DayLogQuery : null;
      final logs = bounded == null
          ? (await source.logs())
              .where(
                  (log) => period.overlaps(log.start, log.latestEnd ?? log.end))
              .toList()
          : await bounded.logsForPeriod(period.start, period.end);
      final tasks = await widget.pilot.tasks();
      final work = source is SQLitePilotStore ? await source.workIndex() : null;
      final assessments = await widget.store.refreshAssessments(
          widget.pilot, widget.planning,
          logIds: logs.map((log) => log.id).toSet());
      final sessions = await widget.pilot.sessions();
      final samples = await widget.store.samples();
      final checkIns = bounded == null
          ? (await source.checkIns())
              .where((item) => period.contains(item.createdAt))
              .toList()
          : await bounded.checkInsForPeriod(period.start, period.end);
      final definitions = await widget.planning.definitions();
      final sleep = await widget.loadSleep?.call() ?? [];
      final organization = await widget.loadOrganization?.call();
      if (!mounted || revision != _revision) return;
      setState(() {
        _work = work;
        _logs = logs;
        _tasks = tasks;
        _assessments = assessments;
        _sessions = sessions;
        _samples = samples;
        _checkIns = checkIns;
        _definitions = definitions;
        _sleep = sleep;
        _organization = organization;
        if (_category != null &&
            !_categories.any((category) => category.id == _category)) {
          _category = null;
        }
        _calculate();
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  List<InsightGroup> get _categories =>
      insightCategoryOptions(_tasks, _organization);
  String? get _categoryLabel => _categories
      .where((category) => category.id == _category)
      .firstOrNull
      ?.label;

  void _calculate() {
    _report = calculateInsights(
        period: _period,
        logs: _logs,
        tasks: _tasks,
        assessments: _assessments,
        definitions: _definitions,
        definitionForLog: widget.definitionForLog,
        workIndex: _work,
        sessions: _sessions,
        samples: _samples,
        checkIns: _checkIns,
        sleepSessions: _sleep,
        organization: _organization,
        category: _category);
  }

  Future<void> _choosePeriod() async {
    final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
        initialDateRange: DateTimeRange(
            start: _period.start,
            end: _period.end.subtract(const Duration(seconds: 1))));
    if (picked == null || !mounted) return;
    if (DateTime.utc(picked.end.year, picked.end.month, picked.end.day)
            .difference(DateTime.utc(
                picked.start.year, picked.start.month, picked.start.day))
            .inDays >=
        366) {
      _message('Choose a range of up to 366 calendar days.');
      return;
    }
    setState(() {
      _period = InsightPeriod(picked.start,
          DateTime(picked.end.year, picked.end.month, picked.end.day + 1));
      _loading = true;
      _report = null;
    });
    await _refresh();
  }

  String _date(DateTime value) =>
      MaterialLocalizations.of(context).formatCompactDate(value);
  String get _dateRange =>
      '${_date(_period.start)} – ${_date(_period.end.subtract(const Duration(seconds: 1)))}';
  String _duration(Duration value) =>
      '${value.inHours}h ${value.inMinutes.remainder(60)}m';
  String _pointValue(double? value) => value == null
      ? '—'
      : _metric.isRating
          ? '${value.toStringAsFixed(1)} / 10'
          : '${value.toStringAsFixed(2)} h';

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _export(List<InsightPoint> points,
      {required bool image, List<InsightPoint>? comparisonPoints}) async {
    setState(() => _exporting = true);
    try {
      final day = _period.start.toIso8601String().split('T').first;
      final name = 'insights-${_metric.name}-$day';
      final csv = insightCsv(_metric, points,
          period: _period,
          grouping: _grouping,
          category: _categoryLabel,
          additionalSeries: {
            if (_comparison != null && comparisonPoints != null)
              _comparison!: comparisonPoints
          });
      late Uint8List bytes;
      if (image) {
        final boundary = _chartKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
        if (boundary == null) throw StateError('Chart is unavailable.');
        final snapshot = await boundary.toImage(pixelRatio: 2);
        try {
          final data =
              await snapshot.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) throw StateError('Could not encode chart.');
          bytes =
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        } finally {
          snapshot.dispose();
        }
      } else {
        bytes = Uint8List.fromList(utf8.encode(csv));
      }
      try {
        final written = await _exportChannel.invokeMethod<bool>('writeExport', {
          'bytes': bytes,
          'mimeType': image ? 'image/png' : 'text/csv',
          'suggestedName': '$name.${image ? 'png' : 'csv'}',
        });
        if (written == true) _message('Export saved.');
      } on MissingPluginException {
        if (image) {
          _message('Image file export is unavailable on this platform.');
        } else {
          await Clipboard.setData(ClipboardData(text: csv));
          _message('CSV copied to clipboard.');
        }
      }
    } catch (error) {
      _message('Could not export: $error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    return Scaffold(
        appBar: AppBar(title: const Text('Insights'), actions: [
          IconButton(
              onPressed: _refresh,
              tooltip: 'Refresh insights',
              icon: const Icon(Icons.refresh)),
        ]),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  OutlinedButton.icon(
                      icon: const Icon(Icons.date_range),
                      onPressed: _choosePeriod,
                      label: Text(_dateRange)),
                  if (_error != null)
                    Card(
                        child: ListTile(
                            title: Text(_error!),
                            trailing: TextButton(
                                onPressed: _refresh,
                                child: const Text('Retry')))),
                  if (report != null) ...[
                    DropdownButtonFormField<String>(
                        value: _category ?? '',
                        isExpanded: true,
                        decoration: const InputDecoration(
                            labelText: 'Activity category'),
                        items: [
                          const DropdownMenuItem(
                              value: '', child: Text('All categories')),
                          for (final category in _categories)
                            DropdownMenuItem(
                                value: category.id,
                                child: Text(category.label,
                                    overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (category) => setState(() {
                              _category = category == '' ? null : category;
                              _calculate();
                            })),
                    const SizedBox(height: 16),
                    _overview(report),
                    _axes(report),
                    _sessionAndState(report),
                    _builder(report),
                  ],
                ],
              ));
  }

  Widget _card(String title, List<Widget> children) => Card(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          ...children,
        ]),
      ));

  Widget _overview(InsightReport report) {
    final elapsed = report.total.elapsed;
    return _card('Activity outcomes', [
      Text(_duration(elapsed),
          style: Theme.of(context).textTheme.headlineMedium),
      Text(
          'Observed elapsed time · ${_duration(report.activityTime)} including simultaneous activity'),
      const SizedBox(height: 12),
      for (final outcome in ActivityOutcome.values)
        _durationBar(_outcomeLabel(outcome),
            report.total.outcomes[outcome] ?? Duration.zero, elapsed),
      const Divider(),
      _labelValue('Nonproductive',
          _duration(report.total.duration(InsightMetric.nonproductive))),
      _labelValue('Unproductive',
          _duration(report.total.duration(InsightMetric.unproductive))),
      const Text(
          'Direct contribution and schedule adherence are assessed independently. Conflicting or insufficient evidence is unknown / mixed.'),
      if (report.approximateEntries > 0)
        Text(
            '${report.approximateEntries} uncertain entries excluded from exact durations.'),
    ]);
  }

  Widget _axes(InsightReport report) => _card('Independent assessments', [
        Text('Goal contribution',
            style: Theme.of(context).textTheme.titleMedium),
        for (final value in InsightContribution.values)
          _labelValue(_contributionLabel(value),
              _duration(report.total.contribution[value] ?? Duration.zero)),
        const Divider(),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title:
              Text('Work time', style: Theme.of(context).textTheme.titleMedium),
          trailing: Text(_duration(report.total.work)),
          children: [
            const Text(
                'Work follows goal links and your choices. Overlapping time counts once.'),
            if (report.total.unclassified > Duration.zero) ...[
              _labelValue(
                  'Work unclassified', _duration(report.total.unclassified)),
              const Text(
                  'Unclassified time has no goal link or rule and no overlapping Work.'),
            ],
          ],
        ),
        Text('Schedule adherence',
            style: Theme.of(context).textTheme.titleMedium),
        for (final value in Adherence.values)
          _labelValue(_capitalize(value.name),
              _duration(report.total.adherence[value] ?? Duration.zero)),
      ]);

  Widget _sessionAndState(InsightReport report) {
    final sleep = report
        .series(InsightMetric.sleep, InsightGrouping.day)
        .where((p) => p.value != null)
        .toList();
    final sleepCount = sleep.fold(0, (sum, p) => sum + (p.count ?? 0));
    return _card('Sessions and state', [
      _labelValue('Active sessions',
          _duration(report.sessionDuration(InsightMetric.active))),
      _labelValue('Break sessions',
          _duration(report.sessionDuration(InsightMetric.breakTime))),
      if (report.sessionOverlap() > Duration.zero)
        _labelValue(
            'Conflicting session time', _duration(report.sessionOverlap())),
      const Text(
          'Completed clock sessions, independent of activity logs and category filters.'),
      const Divider(),
      for (final metric in [
        InsightMetric.physical,
        InsightMetric.mental,
        InsightMetric.stress
      ]) ...[
        Builder(builder: (context) {
          final points = report
              .series(metric, InsightGrouping.day)
              .where((p) => p.value != null)
              .toList();
          final count = points.fold(0, (sum, p) => sum + (p.count ?? 0));
          final sum = points.fold(0.0, (sum, p) => sum + p.value! * p.count!);
          return _labelValue(
              _metricLabel(metric),
              count == 0
                  ? 'No observations'
                  : '${(sum / count).toStringAsFixed(1)} / 10 ($count)');
        }),
      ],
      if (widget.loadSleep != null) ...[
        const Divider(),
        _labelValue('Completed sleep',
            sleepCount == 0 ? 'No observations' : '$sleepCount sessions'),
        if (sleepCount > 0)
          _labelValue('Average sleep',
              '${(sleep.fold(0.0, (total, p) => total + p.value!) / sleepCount).toStringAsFixed(2)} h'),
        const Text(
            'Sleep is grouped by wake date. Recorded interruptions are excluded.'),
      ],
      const Text(
          'State averages include explicit samples and submitted check-ins. Missing observations are left blank in charts.'),
    ]);
  }

  Widget _durationBar(String label, Duration value, Duration total) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(children: [
        _labelValue(label, _duration(value)),
        LinearProgressIndicator(
            value: total == Duration.zero
                ? 0
                : value.inMicroseconds / total.inMicroseconds,
            borderRadius: BorderRadius.circular(6),
            minHeight: 9),
      ]));

  Widget _labelValue(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Text(value, textAlign: TextAlign.end),
      ]));

  Widget _builder(InsightReport report) {
    final metrics = InsightMetric.values
        .where((metric) =>
            metric != InsightMetric.sleep || widget.loadSleep != null)
        .toList();
    final groupings =
        _metric.isLogMetric ? InsightGrouping.values : [InsightGrouping.day];
    final charts = _grouping == InsightGrouping.day
        ? _Chart.values
        : [_Chart.bars, _Chart.table];
    final points = report.series(_metric, _grouping);
    final compareAllowed =
        _grouping == InsightGrouping.day && _chart == _Chart.line;
    final comparisonOptions = metrics
        .where((metric) =>
            metric != _metric && metric.isRating == _metric.isRating)
        .toList();
    final comparison = compareAllowed && comparisonOptions.contains(_comparison)
        ? _comparison
        : null;
    final comparisonPoints = comparison == null
        ? null
        : report.series(comparison, InsightGrouping.day);
    final limit = _chart == _Chart.bars ? 12 : 30;
    final displayed = points.take(limit).toList();
    return _card('Explore data', [
      DropdownButtonFormField<InsightMetric>(
          value: _metric,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Metric'),
          items: [
            for (final metric in metrics)
              DropdownMenuItem(
                  value: metric, child: Text(_metricLabel(metric))),
          ],
          onChanged: (metric) => setState(() {
                _metric = metric!;
                if (_comparison == _metric ||
                    _comparison?.isRating != _metric.isRating) {
                  _comparison = null;
                }
                if (!_metric.isLogMetric) _grouping = InsightGrouping.day;
              })),
      const SizedBox(height: 12),
      DropdownButtonFormField<InsightGrouping>(
          isExpanded: true,
          value: _grouping,
          decoration: const InputDecoration(labelText: 'Group by'),
          items: [
            for (final grouping in groupings)
              DropdownMenuItem(
                  value: grouping, child: Text(_capitalize(grouping.name))),
          ],
          onChanged: (grouping) => setState(() {
                _grouping = grouping!;
                if (_grouping != InsightGrouping.day && _chart == _Chart.line) {
                  _chart = _Chart.bars;
                  _comparison = null;
                }
              })),
      const SizedBox(height: 12),
      Wrap(spacing: 8, children: [
        for (final chart in charts)
          ChoiceChip(
              label: Text(_capitalize(chart.name)),
              selected: _chart == chart,
              onSelected: (_) => setState(() {
                    _chart = chart;
                    if (chart != _Chart.line) _comparison = null;
                  }))
      ]),
      if (compareAllowed) ...[
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          value: comparison?.name ?? '',
          isExpanded: true,
          decoration:
              const InputDecoration(labelText: 'Compare with (same unit)'),
          items: [
            const DropdownMenuItem(value: '', child: Text('No comparison')),
            for (final metric in comparisonOptions)
              DropdownMenuItem(
                  value: metric.name, child: Text(_metricLabel(metric))),
          ],
          onChanged: (value) => setState(() => _comparison = comparisonOptions
              .where((metric) => metric.name == value)
              .firstOrNull),
        ),
      ],
      const SizedBox(height: 12),
      if (_grouping != InsightGrouping.day)
        const Text(
            'Each group counts its own elapsed time once. Groups can overlap, so their totals are not additive.'),
      if (!_metric.isLogMetric && _category != null)
        const Text(
            'Activity category filter does not apply to session or state metrics.'),
      RepaintBoundary(
          key: _chartKey,
          child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('${_metricLabel(_metric)} by ${_grouping.name}',
                            style: Theme.of(context).textTheme.titleMedium),
                        Text(
                            '$_dateRange${_categoryLabel != null && (_metric.isLogMetric || comparison?.isLogMetric == true) ? ' · $_categoryLabel (activity metrics)' : ''}'),
                        const SizedBox(height: 12),
                        if (points.isEmpty)
                          const Text('No data for this selection.')
                        else if (_chart == _Chart.line) ...[
                          Wrap(spacing: 12, runSpacing: 4, children: [
                            _legend(_metricLabel(_metric),
                                Theme.of(context).colorScheme.primary),
                            if (comparison != null)
                              _legend(_metricLabel(comparison),
                                  Theme.of(context).colorScheme.tertiary),
                          ]),
                          SizedBox(
                              height: 180,
                              child: CustomPaint(
                                  painter: _LinePainter(
                                      points,
                                      Theme.of(context).colorScheme,
                                      _metric.isRating,
                                      comparisonPoints),
                                  child: const SizedBox.expand())),
                          Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(points.first.label),
                                Text(points.last.label)
                              ]),
                        ] else if (_chart == _Chart.bars)
                          _bars(displayed)
                        else
                          for (final point in displayed)
                            _labelValue(point.label, _pointValue(point.value)),
                        if (_chart != _Chart.line && points.length > limit)
                          Text(
                              'Showing $limit of ${points.length}. CSV contains every row.'),
                      ])))),
      if (_chart == _Chart.line && points.isNotEmpty)
        ExpansionTile(title: const Text('Chart values'), children: [
          for (final point in displayed)
            _labelValue(point.label, _pointValue(point.value)),
          if (comparison != null && comparisonPoints != null) ...[
            Text(_metricLabel(comparison),
                style: Theme.of(context).textTheme.titleMedium),
            for (final point in comparisonPoints.take(limit))
              _labelValue(point.label, _pointValue(point.value)),
          ],
          if (points.length > limit)
            Text('Showing $limit of ${points.length}. CSV contains every row.'),
        ]),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
            onPressed: _exporting || points.isEmpty
                ? null
                : () => _export(points,
                    image: false, comparisonPoints: comparisonPoints),
            icon: const Icon(Icons.file_download_outlined),
            label: const Text('Export CSV')),
        OutlinedButton.icon(
            onPressed: _exporting || points.isEmpty
                ? null
                : () => _export(points,
                    image: true, comparisonPoints: comparisonPoints),
            icon: const Icon(Icons.image_outlined),
            label: const Text('Save image')),
      ]),
    ]);
  }

  Widget _legend(String label, Color color) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 14, height: 4, color: color),
        const SizedBox(width: 5),
        Text(label),
      ]);

  Widget _bars(List<InsightPoint> points) {
    final max = _metric.isRating
        ? 10.0
        : points.fold(0.0,
            (max, p) => p.value != null && p.value! > max ? p.value! : max);
    return Column(children: [
      for (final point in points)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(children: [
              _labelValue(point.label, _pointValue(point.value)),
              if (point.value != null)
                LinearProgressIndicator(
                    value: max == 0 ? 0 : point.value! / max,
                    borderRadius: BorderRadius.circular(5),
                    minHeight: 8),
            ]))
    ]);
  }
}

String _capitalize(String word) => word[0].toUpperCase() + word.substring(1);
String _outcomeLabel(ActivityOutcome outcome) =>
    outcome == ActivityOutcome.unknownMixed
        ? 'Unknown / mixed'
        : _capitalize(outcome.name);
String _contributionLabel(InsightContribution value) => switch (value) {
      InsightContribution.direct => 'Direct contribution',
      InsightContribution.regression => 'Regression',
      _ => _capitalize(value.name),
    };
String _metricLabel(InsightMetric metric) => switch (metric) {
      InsightMetric.work => 'Work time',
      InsightMetric.elapsed => 'Observed elapsed time',
      InsightMetric.unknownMixed => 'Unknown / mixed',
      InsightMetric.active => 'Active session time',
      InsightMetric.breakTime => 'Break session time',
      InsightMetric.physical => 'Physical energy',
      InsightMetric.mental => 'Mental energy',
      InsightMetric.stress => 'Stress',
      InsightMetric.sleep => 'Sleep duration',
      _ => _capitalize(metric.name),
    };

class _LinePainter extends CustomPainter {
  const _LinePainter(this.points, this.colors, this.rating, this.comparison);
  final List<InsightPoint> points;
  final List<InsightPoint>? comparison;
  final ColorScheme colors;
  final bool rating;
  @override
  void paint(Canvas canvas, Size size) {
    final graph = Rect.fromLTWH(32, 7, size.width - 40, size.height - 14);
    final maximum = rating
        ? 10.0
        : [...points, ...?comparison].fold(1.0,
            (max, p) => p.value != null && p.value! > max ? p.value! : max);
    final grid = Paint()
      ..color = colors.outlineVariant
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = graph.bottom - graph.height * i / 4;
      canvas.drawLine(Offset(graph.left, y), Offset(graph.right, y), grid);
      final label = TextPainter(
          text: TextSpan(
              text: (maximum * i / 4).toStringAsFixed(1),
              style: TextStyle(color: colors.onSurface, fontSize: 10)),
          textDirection: TextDirection.ltr)
        ..layout();
      label.paint(canvas, Offset(0, y - label.height / 2));
      label.dispose();
    }
    void drawSeries(List<InsightPoint> values, Color color) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      Offset? previous;
      for (var i = 0; i < values.length; i++) {
        final value = values[i].value;
        if (value == null) {
          previous = null;
          continue;
        }
        final x = values.length == 1
            ? graph.center.dx
            : graph.left + graph.width * i / (values.length - 1);
        final position =
            Offset(x, graph.bottom - graph.height * value / maximum);
        if (previous != null) canvas.drawLine(previous, position, paint);
        canvas.drawCircle(position, 2.5, paint);
        previous = position;
      }
    }

    drawSeries(points, colors.primary);
    if (comparison != null) drawSeries(comparison!, colors.tertiary);
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.points != points ||
      old.comparison != comparison ||
      old.colors != colors ||
      old.rating != rating;
}
