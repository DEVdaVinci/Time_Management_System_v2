import 'dart:async';

import 'package:flutter/material.dart';

import '../data/tracking_store.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/tracking.dart';
import '../domain/planning.dart';
import 'activity_log_editor.dart';
import 'log_time_field.dart';
import '../data/sqlite_pilot_store.dart';
import 'shared_object.dart';

class TrackingLogPage extends StatefulWidget {
  const TrackingLogPage(
      {super.key,
      required this.store,
      required this.tracking,
      required this.choose,
      this.onCheckIn,
      this.mode = 'active'});
  final PilotStore store;
  final TrackingStore tracking;
  final ChooseLogSubjects choose;
  final VoidCallback? onCheckIn;
  final String mode;
  @override
  State<TrackingLogPage> createState() => _TrackingLogPageState();
}

class _TrackingLogPageState extends State<TrackingLogPage> {
  TrackingPreferences? _prefs;
  List<CurrentActivity> _current = [];
  Map<String, SharedObject> _objects = {};
  String _label(String title, String? id) =>
      _objects[id]?.display(title) ?? title;
  String _meta(String? id) =>
      _objects[id]?.kind == 'undefined' ? ' · Define later' : '';
  List<PilotLog> _logs = [];
  List<PilotCheckIn> _checkIns = [];
  List<SleepEvent> _events = [];
  List<WakingDay> _days = [];
  List<SleepSession> _sleepSessions = [];
  final Set<String> _selected = {};
  DateTime _day = DateTime.now();
  WakingDay? _wakingDay;
  late DateTime _from, _through;
  StreamSubscription<void>? _subscription, _planning;
  Timer? _clock;
  int _request = 0;
  bool _loading = true;
  String? _error;

  DateTime get _now => DateTime.now();
  DateTime _date(DateTime d) => DateTime(d.year, d.month, d.day);
  bool get _waking => _prefs?.dayMode.name == 'waking';
  bool get _sleeping =>
      _events.isNotEmpty &&
      [
        SleepEventKind.bedtime,
        SleepEventKind.resume,
        SleepEventKind.interruption
      ].contains(_events.last.kind);
  bool get _interrupted =>
      _events.isNotEmpty && _events.last.kind == SleepEventKind.interruption;
  String _time(DateTime d) => MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(d.toLocal()),
      alwaysUse24HourFormat: MediaQuery.of(context).alwaysUse24HourFormat);
  String _dayLabel(DateTime d) =>
      MaterialLocalizations.of(context).formatMediumDate(d.toLocal());
  String _duration(Duration duration) {
    final minutes = duration.inMinutes.clamp(0, 1000000000);
    return minutes < 60 ? '$minutes min' : '${minutes ~/ 60}h ${minutes % 60}m';
  }

  @override
  void initState() {
    super.initState();
    _from = _date(_day);
    _through = DateTime(_day.year, _day.month, _day.day + 1);
    _listen();
    _clock = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && (_current.isNotEmpty || _sleeping)) {
        setState(() {
          if (_wakingDay != null && _wakingDay!.end == null) _through = _now;
        });
      }
    });
    _refresh();
  }

  void _listen() {
    _subscription = widget.store.changes.listen((_) => _refresh());
    final source = widget.store;
    if (source is SQLitePilotStore) {
      _planning = source.planning.changes.listen((_) => _refresh());
    }
  }

  @override
  void didUpdateWidget(covariant TrackingLogPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.store != oldWidget.store ||
        widget.tracking != oldWidget.tracking) {
      _subscription?.cancel();
      _planning?.cancel();
      _listen();
      _refresh();
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _subscription?.cancel();
    _planning?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final request = ++_request;
    try {
      final source = widget.store;
      final objects = source is SQLitePilotStore
          ? await sharedObjects(source)
          : <String, SharedObject>{};
      final prefs = await widget.tracking.preferences();
      final current = await widget.tracking.currentActivities();
      final events = (await widget.tracking.sleepEvents())
        ..sort((a, b) => a.at.compareTo(b.at));
      final days = (await widget.tracking.wakingDays(through: _now))
        ..sort((a, b) => a.start.compareTo(b.start));
      WakingDay? day;
      if (prefs.dayMode.name == 'waking' && days.isNotEmpty) {
        if (_wakingDay != null) {
          for (final value in days) {
            if (value.id == _wakingDay!.id) day = value;
          }
        }
        day ??= days.last;
      }
      final from = day?.start ?? _date(_day);
      final to = day == null
          ? DateTime(_day.year, _day.month, _day.day + 1)
          : day.end ?? _now;
      final through =
          to.isAfter(from) ? to : from.add(const Duration(seconds: 1));
      final query = widget.store;
      final logs = query is DayLogQuery
          ? await (query as DayLogQuery).logsForPeriod(from, through)
          : (await query.logs())
              .where((log) =>
                  log.start.isBefore(through) &&
                  (log.latestEnd ?? log.end).isAfter(from))
              .toList();
      final checkIns = query is DayLogQuery
          ? await (query as DayLogQuery).checkInsForPeriod(from, through)
          : (await query.checkIns())
              .where((checkIn) =>
                  !checkIn.createdAt.isBefore(from) &&
                  checkIn.createdAt.isBefore(through))
              .toList();
      if (!mounted || request != _request) return;
      setState(() {
        _prefs = prefs;
        _objects = objects;
        _current = current;
        _events = events;
        _sleepSessions = deriveSleepSessions(events);
        _days = days;
        _wakingDay = day;
        _from = from;
        _through = through;
        _logs = logs;
        _checkIns = checkIns;
        _selected.retainAll(current.map((item) => item.id));
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          _loading = false;
          _error = 'Could not load activity log: $e';
        });
      }
    }
  }

  Future<void> _perform(Future<void> Function() operation) async {
    try {
      await operation();
      await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    }
  }

  void _move(int direction) {
    if (_waking && _days.isNotEmpty) {
      final i = _days.indexWhere((d) => d.id == _wakingDay?.id);
      final next = i + direction;
      if (next >= 0 && next < _days.length) _wakingDay = _days[next];
    } else {
      _day = DateTime(_day.year, _day.month, _day.day + direction);
    }
    _refresh();
  }

  Future<void> _past({bool recent = false, PilotLog? existing}) async {
    final now = _now;
    DateTime? previous;
    if (recent) previous = await widget.tracking.latestBoundary(now);
    final times = existing == null
        ? await shortcuts(widget.store, widget.tracking)
        : <String, DateTime>{};
    if (!mounted) return;
    final logged = await editActivityLog(context,
        store: widget.store,
        times: times,
        onSharedChange: _refresh,
        startInstead: existing != null
            ? null
            : (item) => confirmStart(context, widget.tracking, [item]),
        choose: widget.choose,
        start: previous != null && previous.isBefore(now)
            ? previous
            : now.subtract(const Duration(minutes: 15)),
        end: now,
        existing: existing,
        mode: widget.mode,
        title: existing != null
            ? 'Edit activity'
            : recent
                ? 'Just finished'
                : 'Log past activity');
    if (logged != null) await _perform(() => widget.store.saveLog(logged));
  }

  Future<void> _start({bool quick = false}) async {
    final times = await shortcuts(widget.store, widget.tracking);
    final store = widget.store;
    var at = DateTime.now();
    if (!mounted) return;
    final List<LogSubject>? subjects;
    if (quick) {
      final item = await showDialog<LogSubject>(
          context: context,
          builder: (_) => _QuickCapture(
              objects: _objects.values.where((o) => !o.archived),
              times: times,
              defaultStart: at,
              reusable: store is SQLitePilotStore,
              onStartChanged: (choice) => at = choice));
      subjects = item == null ? null : [item];
    } else {
      subjects = await widget.choose(context, true);
      at = DateTime.now();
    }
    if (!mounted || subjects == null || subjects.isEmpty) return;
    final open = await widget.tracking.currentActivities();
    if (!mounted) return;
    final decision = await chooseEndings(context, widget.tracking, open,
        times: times,
        initial: at,
        showTime: !quick,
        defaultEnd: _prefs?.defaultEndCurrent);
    if (decision == null || !mounted) return;
    await _perform(() async {
      final entries = <CurrentActivity>[];
      WorkDefinition? capture;
      for (final item in subjects!) {
        String? definition = item.definitionId;
        if (quick && item.provisional && store is SQLitePilotStore) {
          definition = newId();
          capture = WorkDefinition(
              id: definition, title: item.title, kind: WorkKind.undefined);
        }
        entries.add(CurrentActivity(
            id: newId(),
            title: item.title,
            taskId: item.taskId,
            definitionId: definition,
            startedAt: decision.at,
            notes: item.notes,
            context: widget.mode));
      }
      await widget.tracking
          .startActivities(entries, endIds: decision.ids, capture: capture);
    });
  }

  Future<void> _editCurrent(CurrentActivity item) async {
    final times = await shortcuts(widget.store, widget.tracking);
    if (!mounted) return;
    await editActivityLog(context,
        choose: widget.choose,
        start: item.startedAt,
        end: _now,
        initial: LogSubject(item.title,
            taskId: item.taskId,
            definitionId: item.definitionId,
            notes: item.notes),
        mode: item.context,
        title: 'Edit activity',
        running: item,
        store: widget.store,
        tracking: widget.tracking,
        times: times,
        onSharedChange: _refresh);
    if (mounted) await _refresh();
  }

  Future<void> _end(Set<String> ids) async {
    if (ids.isEmpty) return;
    final at = _now;
    await _perform(() async {
      await widget.tracking.endActivities(ids, at);
    });
  }

  Future<void> _sleep(SleepEventKind kind, String title) async {
    var at = _now;
    final form = GlobalKey<FormState>();
    final approved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                    title: Text(title),
                    content: SingleChildScrollView(
                        child: Form(
                            key: form,
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (kind == SleepEventKind.bedtime &&
                                      _current.isNotEmpty)
                                    Text(
                                        'Ends ${_current.length} current activities at this time.'),
                                  if (kind == SleepEventKind.bedtime &&
                                      (_prefs?.reminderEnabled ?? true) &&
                                      (_logs.any(_provisional) ||
                                          _current
                                              .any((item) => item.provisional)))
                                    const Text(
                                        'You have unlinked activity to review before the day ends.'),
                                  LogTimeField(
                                      label: 'Time',
                                      value: at,
                                      onChanged: (value) =>
                                          update(() => at = value)),
                                ]))),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('Cancel')),
                      FilledButton(
                          onPressed: () {
                            if (form.currentState?.validate() == true) {
                              Navigator.pop(context, true);
                            }
                          },
                          child: const Text('Record'))
                    ])));
    if (approved != true || !mounted) return;
    await _perform(() async {
      await widget.tracking
          .recordSleepEvent(SleepEvent(id: newId(), kind: kind, at: at));
      if (kind == SleepEventKind.wake) {
        _wakingDay = null;
        _day = _date(at);
      }
    });
  }

  Widget _currentCard() => Card(
      child: Padding(
          padding: const EdgeInsets.all(12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Current activity',
                style: Theme.of(context).textTheme.titleLarge),
            if (_current.isEmpty)
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Text('Nothing is running.')),
            for (final item in _current)
              Row(children: [
                EndMark(
                    item.title,
                    _selected.contains(item.id),
                    () => setState(() {
                          if (!_selected.add(item.id)) {
                            _selected.remove(item.id);
                          }
                        })),
                Expanded(
                    child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(_label(
                            item.title, item.taskId ?? item.definitionId)),
                        subtitle: Text(
                            '${_time(item.startedAt)}${_meta(item.taskId ?? item.definitionId)} · ${_duration(_now.difference(item.startedAt))}${item.taskId == null && item.definitionId == null ? ' · Needs a link' : ''}'),
                        onTap: () => _editCurrent(item))),
                IconButton(
                    tooltip: 'End ${item.title}',
                    onPressed: () => _end({item.id}),
                    icon: const Icon(Icons.stop_circle_outlined)),
              ]),
            if (_current.isNotEmpty)
              Wrap(spacing: 8, children: [
                TextButton(
                    onPressed: _selected.isEmpty
                        ? null
                        : () => _end(Set.of(_selected)),
                    child: const Text('End selected')),
                TextButton(
                    onPressed: () => _end(_current.map((e) => e.id).toSet()),
                    child: const Text('End all')),
              ]),
            FilledButton.icon(
                onPressed: () => _start(),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Start activity')),
            TextButton(
                onPressed: () => _start(quick: true),
                child: const Text('Quick capture')),
          ])));

  Widget _sleepCard() => Card(
      child: Padding(
          padding: const EdgeInsets.all(12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Sleep and waking day',
                style: Theme.of(context).textTheme.titleMedium),
            if (_sleeping)
              Text(_interrupted
                  ? 'Sleep interrupted'
                  : 'Sleep phase in progress'),
            if (_sleepSessions.where((session) => !session.canceled).lastOrNull
                case final session?) ...[
              Text(
                  '${session.isActive ? 'Current' : 'Last'} sleep phase · ${_duration((session.wakeAt ?? _now).difference(session.bedtime))}'),
              Text(
                  '${_duration(session.durationThrough(_now))} sleep excluding ${session.interruptions.length} interruptions'),
            ],
            Wrap(spacing: 8, runSpacing: 4, children: [
              if (!_sleeping)
                OutlinedButton.icon(
                    onPressed: () => _sleep(SleepEventKind.wake, 'Wake up'),
                    icon: const Icon(Icons.wb_sunny_outlined),
                    label: const Text('Wake up')),
              if (!_sleeping)
                OutlinedButton.icon(
                    onPressed: () =>
                        _sleep(SleepEventKind.bedtime, 'Go to bed'),
                    icon: const Icon(Icons.bedtime_outlined),
                    label: const Text('Go to bed')),
              if (_sleeping)
                FilledButton(
                    onPressed: () =>
                        _sleep(SleepEventKind.wake, 'Wake up for the day'),
                    child: const Text('Wake up for the day')),
              if (_sleeping && !_interrupted)
                OutlinedButton(
                    onPressed: () =>
                        _sleep(SleepEventKind.interruption, 'Interrupt sleep'),
                    child: const Text('Wake temporarily')),
              if (_interrupted)
                OutlinedButton(
                    onPressed: () =>
                        _sleep(SleepEventKind.resume, 'Return to sleep'),
                    child: const Text('Return to sleep')),
              if (_sleeping)
                TextButton(
                    onPressed: () =>
                        _perform(() => widget.tracking.cancelBedtime()),
                    child: const Text('Cancel bedtime')),
            ]),
          ])));

  bool _provisional(PilotLog log) =>
      log.taskId == null && log.definitionId == null;
  bool _approximate(PilotLog log) =>
      log.latestStart != null || log.latestEnd != null;
  DateTime _clipStart(DateTime d) => d.isBefore(_from) ? _from : d;
  DateTime _clipEnd(DateTime d) => d.isAfter(_through) ? _through : d;

  List<PilotLog> get _timelineLogs => [
        ..._logs,
        for (final activity in _current.where(
            (a) => a.startedAt.isBefore(_through) && _now.isAfter(_from)))
          PilotLog(
              id: activity.id,
              title: activity.title,
              taskId: activity.taskId,
              definitionId: activity.definitionId,
              start: activity.startedAt,
              end: _now,
              context: activity.context,
              performedSteps: activity.performedSteps,
              customTitle: activity.customTitle,
              notes: activity.notes),
      ];

  bool _running(PilotLog log) =>
      _current.any((activity) => activity.id == log.id);

  void _openTimeline(PilotLog log) {
    final current = _current.where((a) => a.id == log.id).firstOrNull;
    if (current == null) {
      _past(existing: log);
    } else {
      _editCurrent(current);
    }
  }

  List<Widget> _compactTimeline(List<SleepEvent> events) {
    final boundaries = <DateTime>{
      for (final log in _timelineLogs.where((l) => !_approximate(l))) ...[
        _clipStart(log.start),
        _clipEnd(log.end)
      ],
      ...events.map((e) => e.at)
    }.toList()
      ..sort();
    final rows = <Widget>[];
    for (var i = 0; i < boundaries.length; i++) {
      final at = boundaries[i];
      final next = i + 1 < boundaries.length ? boundaries[i + 1] : null;
      final logs = next == null
          ? <PilotLog>[]
          : _timelineLogs
              .where((l) =>
                  !_approximate(l) &&
                  l.start.isBefore(next) &&
                  l.end.isAfter(at))
              .toList();
      rows.add(Row(children: [
        Text(
            '${_time(at)}${DateUtils.isSameDay(at, _from) ? '' : ' · ${_dayLabel(at)}'}',
            style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(width: 8),
        const Expanded(child: Divider())
      ]));
      for (final event in events.where((e) => e.at == at)) {
        rows.add(ListTile(
            dense: true,
            leading: const Icon(Icons.bedtime_outlined),
            title: Text(_sleepLabel(event.kind))));
      }
      for (final log in logs) {
        rows.add(Card(
            child: ListTile(
                dense: true,
                title: Text(_label(log.title, log.taskId ?? log.definitionId)),
                subtitle: Text(
                    '${_duration(log.end.difference(log.start))}${_running(log) ? ' · Current' : ''}${_provisional(log) ? ' · Needs a link' : ''}'),
                onTap: () => _openTimeline(log))));
      }
      if (next != null && logs.isEmpty) {
        rows.add(const Padding(
            padding: EdgeInsets.all(8), child: Text('No activity recorded')));
      }
    }
    for (final log in _logs.where(_approximate)) {
      rows.add(ListTile(
          title: Text(_label(log.title, log.taskId ?? log.definitionId)),
          subtitle: Text(
              'Approximate · ${_time(log.start)} – ${_time(log.latestEnd ?? log.end)}'),
          onTap: () => _past(existing: log)));
    }
    if (rows.isEmpty) rows.add(const Text('Nothing recorded for this period.'));
    return rows;
  }

  String _sleepLabel(SleepEventKind kind) => switch (kind) {
        SleepEventKind.bedtime => 'Went to bed',
        SleepEventKind.wake => 'Woke up',
        SleepEventKind.interruption => 'Sleep interrupted',
        SleepEventKind.resume => 'Returned to sleep',
        SleepEventKind.cancelBedtime => 'Bedtime canceled',
      };

  Widget _proportional(List<SleepEvent> events) {
    final full = _through.difference(_from).inMinutes;
    final interval = _prefs?.intervalMinutes ?? 15;
    final scale = (36.0 / interval).clamp(0.2, 8.0).toDouble();
    final logs = _timelineLogs.where((l) => !_approximate(l)).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final lanes = <DateTime>[];
    final laneFor = <String, int>{};
    for (final log in logs) {
      var lane = lanes.indexWhere((last) => !last.isAfter(log.start));
      if (lane == -1) {
        lane = lanes.length;
        lanes.add(log.end);
      } else {
        lanes[lane] = log.end;
      }
      laneFor[log.id] = lane;
    }
    final scheme = Theme.of(context).colorScheme;
    double y(DateTime time) =>
        time.difference(_from).inMilliseconds / 60000 * scale;
    final laneCount = lanes.isEmpty ? 1 : lanes.length;
    return LayoutBuilder(builder: (context, box) {
      final laneWidth =
          ((box.maxWidth - 58) / laneCount).clamp(96.0, 280.0).toDouble();
      return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
              width: 58 + laneWidth * laneCount,
              height: (full * scale + 32).clamp(72.0, 100000.0).toDouble(),
              child: Stack(children: [
                for (var minute = 0; minute <= full; minute += interval)
                  Positioned(
                      top: minute * scale,
                      left: 0,
                      right: 0,
                      child: Row(children: [
                        SizedBox(
                            width: 55,
                            child: Text(
                                _time(_from.add(Duration(minutes: minute))),
                                style: Theme.of(context).textTheme.labelSmall)),
                        const Expanded(child: Divider(height: 1))
                      ])),
                for (final log in logs)
                  Positioned(
                      top: y(_clipStart(log.start)),
                      left: 58 + laneFor[log.id]! * laneWidth,
                      width: laneWidth - 3,
                      height: (y(_clipEnd(log.end)) - y(_clipStart(log.start)))
                          .clamp(3.0, 100000.0)
                          .toDouble(),
                      child: Tooltip(
                          message:
                              '${_label(log.title, log.taskId ?? log.definitionId)} · ${_duration(log.end.difference(log.start))}',
                          child: Material(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(4),
                              child: InkWell(
                                  onTap: () => _openTimeline(log),
                                  child: ClipRect(
                                      child: Padding(
                                          padding: const EdgeInsets.all(3),
                                          child: Text(
                                              _label(
                                                  log.title,
                                                  log.taskId ??
                                                      log.definitionId),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelSmall,
                                              overflow:
                                                  TextOverflow.clip))))))),
                for (final event in events)
                  Positioned(
                      top: y(event.at),
                      left: 58,
                      right: 0,
                      child: IgnorePointer(
                          child: Text(_sleepLabel(event.kind),
                              style: TextStyle(
                                  fontSize: 11,
                                  color: scheme.onSurface,
                                  backgroundColor: scheme.surface)))),
              ])));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!),
        TextButton(onPressed: _refresh, child: const Text('Retry'))
      ]));
    }
    final events = _events
        .where((e) => !e.at.isBefore(_from) && !e.at.isAfter(_through))
        .toList();
    final pending = _logs.where(_provisional).toList();
    final exact = _logs
        .where((log) => !_approximate(log))
        .map((log) => PilotLog(
            id: log.id,
            title: log.title,
            start: _clipStart(log.start),
            end: _clipEnd(log.end)))
        .toList();
    return Center(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740),
            child: ListView(padding: const EdgeInsets.all(16), children: [
              _currentCard(),
              _sleepCard(),
              Wrap(spacing: 8, runSpacing: 4, children: [
                FilledButton.tonalIcon(
                    onPressed: () => _past(recent: true),
                    icon: const Icon(Icons.history),
                    label: const Text('Just finished')),
                OutlinedButton.icon(
                    onPressed: () => _past(),
                    icon: const Icon(Icons.add),
                    label: const Text('Log past activity'))
              ]),
              if ((_prefs?.reminderEnabled ?? true) && pending.isNotEmpty)
                Card(
                    child: ListTile(
                        leading: const Icon(Icons.link_off),
                        title: Text(
                            '${pending.length} entries need a linked object'),
                        subtitle: const Text(
                            'Tap to finish defining the earliest entry.'),
                        onTap: () => _past(existing: pending.last))),
              const Divider(),
              Row(children: [
                IconButton(
                    tooltip: 'Previous day',
                    onPressed: () => _move(-1),
                    icon: const Icon(Icons.chevron_left)),
                Expanded(
                    child: Text(
                        _wakingDay == null
                            ? _dayLabel(_from)
                            : 'Waking day · ${_dayLabel(_from)}',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium)),
                IconButton(
                    tooltip: 'Next day',
                    onPressed: () => _move(1),
                    icon: const Icon(Icons.chevron_right)),
                TextButton(
                    onPressed: () {
                      _day = _now;
                      _wakingDay = null;
                      _refresh();
                    },
                    child: const Text('Today'))
              ]),
              Text(
                  '${_duration(elapsedCoverage(exact))} recorded elapsed time · ${_duration(exact.fold(Duration.zero, (sum, log) => sum + log.end.difference(log.start)))} activity time'),
              if (_wakingDay != null)
                Text(
                    '${_time(_from)} – ${_time(_through)} · ${_duration(_through.difference(_from))} awake'),
              if (_waking && _wakingDay == null)
                const Text(
                    'Record a wake-up time to begin waking-day tracking.'),
              const SizedBox(height: 8),
              if (_prefs?.compact ?? true)
                ..._compactTimeline(events)
              else ...[
                _proportional(events),
                for (final log in _logs.where(_approximate))
                  ListTile(
                      title: Text(
                          _label(log.title, log.taskId ?? log.definitionId)),
                      subtitle: const Text('Approximate time'),
                      onTap: () => _past(existing: log)),
              ],
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Check-ins'),
                  trailing: TextButton(
                      onPressed: widget.onCheckIn,
                      child: const Text('Check in'))),
              for (final checkIn in _checkIns)
                ListTile(
                    title: Text(checkIn.activity.isEmpty
                        ? 'Check-in'
                        : checkIn.activity),
                    subtitle: Text(
                        '${_time(checkIn.createdAt)} · Next: ${checkIn.next}')),
            ])));
  }
}

/// Keep the same field and keyboard when a match is chosen or edited. A name
/// alone is not an identity: a caller must explicitly choose an existing object.
class _QuickCapture extends StatefulWidget {
  const _QuickCapture(
      {required this.objects,
      required this.times,
      required this.defaultStart,
      required this.reusable,
      required this.onStartChanged});
  final Iterable<SharedObject> objects;
  final Map<String, DateTime> times;
  final DateTime defaultStart;
  final bool reusable;
  final ValueChanged<DateTime> onStartChanged;
  @override
  State<_QuickCapture> createState() => _QuickCaptureState();
}

class _QuickCaptureState extends State<_QuickCapture> {
  final form = GlobalKey<FormState>();
  final name = TextEditingController();
  String notes = '';
  SharedObject? link;
  late DateTime at = widget.defaultStart;
  int shortcut = 0;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void select(SharedObject item) {
    setState(() {
      link = item;
      name.value = TextEditingValue(
          text: item.title,
          selection: TextSelection.collapsed(offset: item.title.length));
    });
    FocusScope.of(context).unfocus();
  }

  void submit() {
    if (!form.currentState!.validate()) return;
    widget.onStartChanged(at);
    Navigator.pop(
        context,
        LogSubject(name.text.trim(),
            taskId: link?.subject.taskId,
            definitionId: link?.subject.definitionId,
            notes: notes));
  }

  @override
  Widget build(BuildContext context) {
    final title = name.text.trim();
    final query = title.toLowerCase();
    final matches = title.isEmpty || link != null
        ? const <SharedObject>[]
        : widget.objects
            .where((o) => o.title.toLowerCase().contains(query))
            .toList();
    final exact = matches.where((o) => o.title.toLowerCase() == query);
    final partial = matches.where((o) => o.title.toLowerCase() != query);
    return AlertDialog(
        title: const Text('Quick capture'),
        content: Form(
            key: form,
            child: SingleChildScrollView(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  TextFormField(
                      controller: name,
                      autofocus: true,
                      decoration: InputDecoration(
                          labelText: 'What are you doing?',
                          helperText: link?.kind),
                      onChanged: (v) => setState(() {
                            if (v != link?.title) link = null;
                          })),
                  for (final o in exact.followedBy(partial).take(4))
                    ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(o.title),
                        subtitle: Text(o.kind),
                        onTap: () => select(o)),
                  TextField(
                      decoration:
                          const InputDecoration(labelText: 'Notes (optional)'),
                      onChanged: (v) => notes = v.trim()),
                  LogTimeField(
                      key: ValueKey(shortcut),
                      label: 'Start',
                      value: at,
                      onChanged: (v) => setState(() => at = v)),
                  StartShortcuts(
                      widget.times,
                      (v) => setState(() {
                            shortcut++;
                            at = v;
                          })),
                  if (widget.reusable && link == null)
                    Text(exact.isEmpty
                        ? 'New names are saved for reuse. Define the type later.'
                        : 'Tap a match to reuse it or start a separate object.'),
                  if (at.isAfter(DateTime.now()))
                    const Text('Choose a start no later than now.'),
                ]))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed:
                  title.isEmpty || at.isAfter(DateTime.now()) ? null : submit,
              child: Text(exact.isNotEmpty ? 'Start new' : 'Start'))
        ]);
  }
}
