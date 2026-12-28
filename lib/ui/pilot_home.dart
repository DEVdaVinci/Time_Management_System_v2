import 'dart:async';

import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;

import '../domain/pilot_store.dart' hide Row;
import '../domain/review.dart';
import '../domain/calendar_time.dart';
import '../data/tracking_store.dart';
import '../data/organization_store.dart';
import '../data/planning_store.dart';
import '../domain/planning.dart';
import '../domain/tracking.dart';
import 'activity_log_editor.dart';
import 'shared_object.dart';
import '../data/sqlite_pilot_store.dart';
import '../domain/day_plan.dart';
import 'day_builder.dart';
import 'tracking_log_page.dart';
import 'object_selector.dart';
import 'organization_home.dart';
import 'planning_home.dart';
import 'feature_directory.dart';
import 'calendar_grid.dart';

/// The daily-use shell. Every screen reads the same persisted store.
class PilotHome extends StatefulWidget {
  const PilotHome(
      {super.key,
      required this.store,
      this.onVoice,
      this.onPlan,
      this.onTemplates,
      this.onDeviceSettings,
      this.onReview,
      this.onAlarms,
      this.onCheckIn,
      this.onBackup,
      this.onAppearance,
      this.onOrganization,
      this.onInsights,
      this.tracking,
      this.organization,
      this.planning,
      this.zoneId,
      this.loadReviewSettings});

  final PilotStore store;
  final VoidCallback? onVoice;
  final VoidCallback? onPlan;
  final VoidCallback? onTemplates;
  final VoidCallback? onDeviceSettings;
  final VoidCallback? onReview;
  final VoidCallback? onAlarms;
  final VoidCallback? onCheckIn;
  final VoidCallback? onBackup;
  final VoidCallback? onAppearance;
  final VoidCallback? onOrganization, onInsights;
  final TrackingStore? tracking;
  final OrganizationStore? organization;
  final PlanningStore? planning;
  final String? zoneId;
  final Future<ReviewSettings> Function()? loadReviewSettings;

  @override
  State<PilotHome> createState() => _PilotHomeState();
}

class _PilotHomeState extends State<PilotHome> {
  int _index = 0;
  int _refreshGeneration = 0;
  int _logRefreshGeneration = 0;
  bool _loading = true;
  bool _logLoading = false;
  String? _error;
  String? _logError;
  String _search = '';
  final _searchController = TextEditingController();
  bool _showCompleted = false;
  String? _categoryFilter;
  String? _tagFilter;
  int? _priorityFilter;
  String _dueFilter = 'Any deadline';
  String _taskSort = 'Deadline';
  bool _inbox = false;
  DateTime _calendarDate = DateTime.now();
  int _calendarMode = 0;
  bool _calendarAgenda = false;
  DateTime _logDate = DateTime.now();
  List<PilotTask> _tasks = [];
  List<PilotCapture> _captures = [];
  List<PilotBlock> _blocks = [];

  PlanChoices? _options;
  WorkIndex? _work;
  List<PilotLog> _todayLogs = const [];
  List<LogAssessment> _todayAssessments = const [];
  Duration _aligned = Duration.zero;
  DateTime? _workDay;
  Duration _finishedWork = Duration.zero;
  int? _lastMinute;
  String _plannedWork(PilotBlock block) {
    final index = _work;
    if (index == null) return '';
    final planned = _planned[block.taskId];
    if (planned == null) return '${index.explain(block.taskId)}\n';
    final choices = planned.items
        .where((item) => item.status != 'skipped')
        .map((item) => item.selected)
        .toSet();
    if (choices.isEmpty || choices.contains(null)) {
      return 'Work depends on your choices\n';
    }
    final classifications = choices.map(index.counts).toSet();
    if (classifications.length > 1) return 'Mixed Work classifications\n';
    if (choices.length == 1) return '${index.explain(choices.first)}\n';
    return switch (classifications.single) {
      true => 'All selected items count as Work\n',
      false => 'Selected items are excluded from Work\n',
      null => 'Work unclassified\n'
    };
  }

  // Use the same goal-based coverage as Review, independent of sessions or
  // block labels. Limit history reads to Today and to the current local date.
  void _updateWorkTotal(DateTime now) {
    if (_work == null || _todayLogs.isEmpty) {
      _finishedWork = Duration.zero;
      _aligned = Duration.zero;
      return;
    }
    final totals = reviewTotals(
        _day(now), now, _todayLogs, _todayAssessments, _tasks,
        workIndex: _work);
    _finishedWork = totals.work;
    _aligned = totals.byAdherence[Adherence.aligned] ?? Duration.zero;
  }

  Map<String, DayBlock> _planned = {};
  Map<String, DayPlan> _owners = {};
  Future<void> _buildDay(DateTime date,
      {bool copy = false, bool template = false}) async {
    final source = _store;
    if (source is! SQLitePilotStore) return;
    final plans = await source.dayPlans();
    final options = await PlanChoices.load(source);
    if (!mounted) return;
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => DayBuilder(source, _day(date), options,
                copy: copy,
                template: template,
                source: plans
                    .where((p) => DateUtils.isSameDay(p.date, date))
                    .firstOrNull)));
    if (mounted) await _refresh();
  }

  void _openBlock(PilotBlock block) {
    if (_owners.containsKey(block.taskId)) {
      _buildDay(_owners[block.taskId]!.date!);
      return;
    }
    _editBlock(block: block);
  }

  List<PilotLog> _logs = [];
  List<PilotSession> _sessions = [];
  List<PilotCheckIn> _checkIns = [];
  List<PilotReminder> _reminders = [];
  StreamSubscription<void>? _subscription;
  StreamSubscription<void>? _plansSubscription;
  StreamSubscription<void>? _reviewSubscription;
  Timer? _clock;
  OrganizationSnapshot? _organization;
  final Set<String> _reminded = {};
  List<CurrentActivity> _currentActivities = [];
  int _pendingCount = 0;
  bool _checkingPending = false;

  PilotStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _subscription = _store.changes.listen((_) => _refresh());
    final source = _store;
    final planning = widget.planning ??
        (source is SQLitePilotStore ? source.planning : null);
    _plansSubscription = planning?.changes.listen((_) => _refresh());
    if (source is SQLitePilotStore) {
      _reviewSubscription = source.review.changes.listen((_) {
        if (_index == 0) unawaited(_refresh());
      });
    }
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      if (mounted && _index == 0) {
        final minute = now.millisecondsSinceEpoch ~/ 60000;
        if (_lastMinute != minute) {
          _lastMinute = minute;
          if (_store is SQLitePilotStore &&
              !DateUtils.isSameDay(now, _workDay)) {
            unawaited(_refresh());
          } else {
            setState(() => _updateWorkTotal(now));
          }
        } else if (_currentSession != null) {
          setState(() {});
        }
      }
      if (mounted && DateTime.now().second % 15 == 0) {
        unawaited(_checkPending());
      }
    });
    _refresh();
  }

  @override
  void dispose() {
    _reviewSubscription?.cancel();
    _plansSubscription?.cancel();
    _subscription?.cancel();
    _clock?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final request = ++_refreshGeneration;
    if (_index == 3 && widget.tracking == null) unawaited(_refreshLogs());
    try {
      final tasks = await _store.tasks();
      final captures = await _store.captures();
      final source = _store;
      final schedule =
          source is SQLitePilotStore ? await source.scheduleSnapshot() : null;
      final blocks = schedule?.blocks ?? await source.blocks();
      final plans = schedule?.plans ?? const <DayPlan>[];
      final sessions = await _store.sessions();
      final reminders = await _store.reminders();
      final organization = await widget.organization?.snapshot();
      final currentActivities =
          await widget.tracking?.currentActivities() ?? <CurrentActivity>[];
      final day = _day(DateTime.now());
      final isToday = _index == 0;
      final logs = source is SQLitePilotStore && isToday
          ? await source.logsForPeriod(day, _nextDay(day))
          : <PilotLog>[];
      final assessments = source is SQLitePilotStore && logs.isNotEmpty
          ? await source.review.refreshAssessments(source, source.planning,
              logIds: logs.map((l) => l.id).toSet())
          : <LogAssessment>[];
      final work = source is SQLitePilotStore &&
              (logs.isNotEmpty ||
                  tasks.isNotEmpty ||
                  currentActivities.isNotEmpty ||
                  plans.isNotEmpty ||
                  sessions.any((s) => s.endedAt == null))
          ? await source.workIndex(tasks: tasks)
          : null;
      final options = source is SQLitePilotStore && plans.isNotEmpty
          ? await PlanChoices.load(source, tasks: tasks, workIndex: work)
          : null;
      if (!mounted || request != _refreshGeneration) return;
      setState(() {
        _tasks = tasks;
        _captures = captures;
        _blocks = blocks;

        _options = options;
        _work = work;
        if (isToday) {
          _workDay = day;
          _todayLogs = logs;
          _todayAssessments = assessments;
          _updateWorkTotal(DateTime.now());
        }
        _planned = {
          for (final p in plans)
            for (final b in p.blocks) 'plan:${b.id}': b
        };
        _owners = {
          for (final p in plans)
            for (final b in p.blocks) 'plan:${b.id}': p
        };
        _sessions = sessions;
        _reminders = reminders;
        _organization = organization;
        _currentActivities = currentActivities;
        _loading = false;
        _error = null;
      });
      unawaited(_checkPending());
    } catch (error) {
      if (!mounted || request != _refreshGeneration) return;
      setState(() {
        _loading = false;
        _error = 'Could not load local data. Please retry.';
      });
    }
  }

  Future<void> _refreshLogs({bool reset = false}) async {
    if (!mounted || _index != 3) return;
    final request = ++_logRefreshGeneration;
    final from = _day(_logDate);
    final through = _nextDay(_logDate);
    if (reset) {
      setState(() {
        _logLoading = true;
        _logError = null;
        _logs = [];
        _checkIns = [];
      });
    }
    final source = _store;
    try {
      final logs = source is DayLogQuery
          ? await (source as DayLogQuery).logsForPeriod(from, through)
          : (await source.logs())
              .where((log) =>
                  log.start.isBefore(through) &&
                  (log.latestEnd ?? log.end).isAfter(from))
              .toList();
      if (!mounted || _index != 3 || request != _logRefreshGeneration) return;
      final checkIns = source is DayLogQuery
          ? await (source as DayLogQuery).checkInsForPeriod(from, through)
          : (await source.checkIns())
              .where((checkIn) =>
                  !checkIn.createdAt.isBefore(from) &&
                  checkIn.createdAt.isBefore(through))
              .toList();
      if (!mounted || _index != 3 || request != _logRefreshGeneration) return;
      setState(() {
        _logs = logs;
        _checkIns = checkIns;
        _logLoading = false;
        _logError = null;
      });
    } catch (error) {
      if (!mounted || _index != 3 || request != _logRefreshGeneration) return;
      setState(() {
        _logLoading = false;
        _logError = 'Could not load this day. Please retry.';
      });
    }
  }

  void _navigate(int index) {
    if (_index == index) return;
    setState(() => _index = index);
    if (index == 0 && _store is SQLitePilotStore) unawaited(_refresh());
    if (index == 3 && widget.tracking == null) {
      unawaited(_refreshLogs(reset: true));
    } else {
      ++_logRefreshGeneration;
    }
  }

  void _selectLogDay(DateTime date) {
    if (_day(date) == _day(_logDate)) return;
    setState(() => _logDate = date);
    unawaited(_refreshLogs(reset: true));
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
      // The store emits a change after the local transaction commits.
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save: $error')),
        );
      }
    }
  }

  Future<List<SelectableObject>> _selectableObjects() async {
    final tasks = await _store.tasks();
    final definitions =
        await widget.planning?.definitions() ?? <WorkDefinition>[];
    final now = DateTime.now();
    final from = now.subtract(const Duration(days: 30));
    final source = _store;
    final logs = source is DayLogQuery
        ? await (source as DayLogQuery).logsForPeriod(from, now)
        : (await source.logs()).where((log) => log.end.isAfter(from)).toList();
    final counts = <String, int>{};
    final lastUsed = <String, DateTime>{};
    for (final log in logs) {
      final id = log.taskId ?? log.definitionId;
      if (id == null) continue;
      counts[id] = (counts[id] ?? 0) + 1;
      if (lastUsed[id] == null || lastUsed[id]!.isBefore(log.end)) {
        lastUsed[id] = log.end;
      }
    }
    return [
      for (final task in tasks.where((t) => !t.archived))
        SelectableObject(
            ref: ObjectRef(OrganizationKind.task, task.id),
            title: task.title,
            subtitle: task.description,
            lastUsedAt: lastUsed[task.id],
            useCount: counts[task.id] ?? 0),
      for (final definition in definitions.where((d) => !d.archived))
        SelectableObject(
            ref: ObjectRef(
                definition.kind == WorkKind.action
                    ? OrganizationKind.action
                    : OrganizationKind.activity,
                definition.id),
            title: definition.title,
            undefined: definition.kind == WorkKind.undefined,
            subtitle: definition.description,
            lastUsedAt: lastUsed[definition.id],
            useCount: counts[definition.id] ?? 0),
    ];
  }

  Future<List<LogSubject>?> _chooseLogSubjects(
      BuildContext selectorContext, bool multiple) async {
    final objects = await _selectableObjects();
    final organization =
        await widget.organization?.snapshot() ?? const OrganizationSnapshot();
    if (!selectorContext.mounted) return null;
    final selected = await showObjectSelector(selectorContext,
        objects: objects,
        organization: organization,
        multiple: multiple,
        title: 'Choose activity',
        onQuickCreate: _store is! SQLitePilotStore
            ? null
            : (text) async {
                final object = await editShared(
                    selectorContext, _store as SQLitePilotStore, null,
                    initial: text);
                if (object == null) return null;
                return SelectableObject(
                    ref: ObjectRef(
                        object.kind == 'task'
                            ? OrganizationKind.task
                            : object.kind == 'action'
                                ? OrganizationKind.action
                                : OrganizationKind.activity,
                        object.id),
                    undefined: object.kind == 'undefined',
                    title: object.title);
              },
        allowedKinds: const {
          OrganizationKind.task,
          OrganizationKind.activity,
          OrganizationKind.action
        }, onCreate: (kind) async {
      if (kind == OrganizationKind.task) return _editTask();
      if (widget.planning == null || !selectorContext.mounted) return null;
      return createWorkDefinition(selectorContext,
          store: widget.planning!,
          pilot: _store,
          organization: widget.organization,
          kind: kind == OrganizationKind.action
              ? WorkKind.action
              : WorkKind.activity);
    });
    if (selected == null) return null;
    final available = await _selectableObjects();
    return [
      for (final ref in selected)
        for (final item in available.where((o) => o.ref == ref))
          LogSubject(item.title,
              taskId: ref.kind == OrganizationKind.task ? ref.id : null,
              definitionId: ref.kind == OrganizationKind.task ? null : ref.id)
    ];
  }

  Future<void> _checkPending({bool transition = false}) async {
    if (_checkingPending || widget.tracking == null) return;
    _checkingPending = true;
    try {
      final preferences = await widget.tracking!.preferences();
      final now = DateTime.now();
      final days = preferences.dayMode == TrackingDayMode.waking
          ? await widget.tracking!.wakingDays(through: now)
          : <WakingDay>[];
      final from = days.isNotEmpty ? days.last.start : _day(now);
      final store = _store;
      final logs = store is DayLogQuery
          ? await (store as DayLogQuery)
              .logsForPeriod(from, now.add(const Duration(seconds: 1)))
          : await store.logs();
      final pending = logs
          .where((log) =>
              log.taskId == null &&
              log.definitionId == null &&
              !log.end.isBefore(from) &&
              !log.end.isAfter(now))
          .toList();
      final current = await widget.tracking!.currentActivities();
      final candidates = <String, DateTime>{
        for (final log in pending) log.id: log.end,
        for (final value in current.where((item) => item.provisional))
          value.id: value.startedAt
      };
      if (!mounted) return;
      setState(() =>
          _pendingCount = preferences.reminderEnabled ? candidates.length : 0);
      if (!preferences.reminderEnabled || candidates.isEmpty) return;
      var alert = transition;
      for (final entry in candidates.entries) {
        final age = now.difference(entry.value).inMinutes;
        final time = age >= 60
            ? 60
            : age >= 30
                ? 30
                : age >= 15
                    ? 15
                    : 0;
        if (time > 0 && age <= 120 && _reminded.add('${entry.key}:$time')) {
          alert = true;
        }
      }
      if (alert && ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('${candidates.length} activities need a linked object.'),
            action: SnackBarAction(
                label: 'Review', onPressed: () => _navigate(3))));
      }
    } catch (_) {/* The log page retains its own retry state. */} finally {
      _checkingPending = false;
    }
  }

  PilotTask? _task(String? id) {
    for (final task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  PilotSession? get _currentSession {
    for (final session in _sessions.reversed) {
      if (session.endedAt == null) return session;
    }
    return null;
  }

  Future<void> _sharedEditor(String id) async {
    final source = _store;
    if (source is! SQLitePilotStore) return;
    final object = (await sharedObjects(source))[id];
    if (!mounted || object == null) return;
    await editShared(context, source, object);
  }

  String _title(String? id) =>
      _planned[id]?.name ?? _task(id)?.title ?? 'Unspecified activity';
  List<PilotTask> get _availableTasks => _tasks
      .where((task) => !task.archived && !task.effectiveCompleted)
      .toList();

  static DateTime _day(DateTime value) =>
      DateTime(value.year, value.month, value.day);
  static DateTime _nextDay(DateTime value) =>
      DateTime(value.year, value.month, value.day + 1);
  static bool _overlaps(DateTime start, DateTime end, DateTime day) =>
      start.isBefore(_nextDay(day)) && end.isAfter(_day(day));

  String _time(DateTime value) =>
      MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(value.toLocal()),
      );
  String _date(DateTime value) =>
      MaterialLocalizations.of(context).formatMediumDate(value.toLocal());
  String _range(DateTime start, DateTime end) =>
      '${_time(start)} – ${_time(end)}';

  @override
  Widget build(BuildContext context) {
    const titles = ['Today', 'Tasks', 'Calendar', 'Activity log'];
    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_index]),
        actions: [
          if (widget.onPlan != null)
            IconButton(
                tooltip: 'Life plan and goals',
                onPressed: widget.onPlan,
                icon: const Icon(Icons.flag_outlined,
                    semanticLabel: 'Life plan and goals')),
          if (widget.onTemplates != null && _index == 2)
            IconButton(
                tooltip: 'Schedule templates',
                onPressed: widget.onTemplates,
                icon: const Icon(Icons.dashboard_customize_outlined,
                    semanticLabel: 'Schedule templates')),
          IconButton(
            tooltip: 'Voice',
            onPressed: widget.onVoice ?? () => _showSettings(),
            icon: const Icon(Icons.mic_none_rounded, semanticLabel: 'Voice'),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: _showSettings,
            icon:
                const Icon(Icons.settings_outlined, semanticLabel: 'Settings'),
          ),
          IconButton(
              tooltip: 'All features',
              onPressed: _showDirectory,
              icon: const Icon(Icons.apps)),
          const SizedBox(width: 6),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child:
                      FilledButton(onPressed: _refresh, child: Text(_error!)))
              : switch (_index) {
                  1 => _taskPage(),
                  2 => _calendar(),
                  3 => widget.tracking == null
                      ? _logPage()
                      : TrackingLogPage(
                          store: _store,
                          tracking: widget.tracking!,
                          choose: _chooseLogSubjects,
                          onCheckIn: widget.onCheckIn ?? _checkIn,
                          mode: _currentSession?.mode ?? 'active'),
                  _ => _today(),
                },
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _navigate,
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.today_outlined), label: 'Today'),
          NavigationDestination(
              icon: Icon(Icons.checklist_rounded), label: 'Tasks'),
          NavigationDestination(
              icon: Icon(Icons.calendar_month_outlined), label: 'Calendar'),
          NavigationDestination(
              icon: Icon(Icons.history_rounded), label: 'Log'),
        ],
      ),
    );
  }

  Widget _page(String key, List<Widget> children) {
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            key: PageStorageKey(key),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            children: children,
          ),
        ),
      ),
    );
  }

  Widget _lazyPage(String key, List<Widget> head, int count,
      Widget Function(int) itemBuilder) {
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView.builder(
            key: PageStorageKey(key),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            itemCount: count + 1,
            itemBuilder: (context, index) => index == 0
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: head)
                : itemBuilder(index - 1),
          ),
        ),
      ),
    );
  }

  Widget _heading(String label, {Widget? action}) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 10),
        child: Row(
          children: [
            Expanded(
                child:
                    Text(label, style: Theme.of(context).textTheme.titleLarge)),
            if (action != null) action,
          ],
        ),
      );

  Widget _empty(String message) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(message, style: Theme.of(context).textTheme.bodyMedium),
      );

  Widget _today() {
    final now = DateTime.now();
    final session = _currentSession;
    final current = _blocks
        .where((block) =>
            !now.isBefore(block.start) &&
            now.isBefore(block.latestEnd ?? block.end))
        .toList();
    final upcoming = _blocks
        .where((block) =>
            block.start.isAfter(now) && _overlaps(block.start, block.end, now))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final scheme = Theme.of(context).colorScheme;
    return _page('today', [
      Row(children: [
        Expanded(
            child: Text(_date(now),
                style: Theme.of(context).textTheme.titleMedium)),
        if (_store is SQLitePilotStore)
          TextButton.icon(
              onPressed: () => _buildDay(now),
              icon: const Icon(Icons.dashboard_customize_outlined),
              label: const Text('Build day')),
      ]),
      if (_work != null) ...[
        if (session?.taskId != null)
          Text(
              '${_title(session!.taskId)} · ${_work!.explain(session.taskId)}'),
        for (final a in _currentActivities)
          Text('${a.title} · ${_work!.explain(a.taskId ?? a.definitionId)}'),
      ],
      const SizedBox(height: 12),
      Card(
        color: scheme.primaryContainer,
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  session == null
                      ? 'READY TO FOCUS'
                      : session.mode == 'break'
                          ? 'ON A BREAK'
                          : 'IN PROGRESS',
                  style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Text(
                  session != null
                      ? session.mode == 'break' && session.taskId == null
                          ? 'Break'
                          : _title(session.taskId)
                      : current.isNotEmpty
                          ? _title(current.first.taskId)
                          : 'What matters today?',
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(color: scheme.onPrimaryContainer)),
              if (session?.plannedEnd != null)
                Text(_remaining(session!.plannedEnd!, now),
                    style: Theme.of(context).textTheme.headlineMedium),
              if (current.isNotEmpty)
                Text(current
                    .map((block) => block.contextLabel)
                    .toSet()
                    .join(' · ')),
              if (session != null)
                Text('Started at ${_time(session.startedAt)}'),
              if (session?.mode == 'break' && session?.resumeTaskId != null)
                Text('Resume: ${_title(session!.resumeTaskId)}'),
              if (session == null &&
                  current.isNotEmpty &&
                  (_task(current.first.taskId)?.purpose.isNotEmpty ?? false))
                Text(_task(current.first.taskId)!.purpose),
              if (session?.mode == 'active' &&
                  (_task(session!.taskId)?.purpose.isNotEmpty ?? false))
                Text(_task(session.taskId)!.purpose),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (session == null)
                  FilledButton.icon(
                      onPressed: _startWork,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Start work')),
                if (session?.mode == 'active' ||
                    (session == null && _currentActivities.isNotEmpty))
                  FilledButton.icon(
                      onPressed: _startBreak,
                      icon: const Icon(Icons.coffee_outlined),
                      label: const Text('Break')),
                if (session?.mode == 'break')
                  FilledButton.icon(
                      onPressed: _resume,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Resume work')),
                if (session != null)
                  OutlinedButton(
                      onPressed: _stopWork, child: const Text('Stop')),
                OutlinedButton.icon(
                    onPressed: _editLog,
                    icon: const Icon(Icons.edit_note),
                    label: const Text('Log time')),
              ]),
            ],
          ),
        ),
      ),
      const SizedBox(height: 14),
      if (widget.tracking != null)
        Card(
            child: ListTile(
                leading: const Icon(Icons.history),
                title: Text(_currentActivities.isEmpty
                    ? 'Activity log'
                    : '${_currentActivities.length} current activities'),
                subtitle: Text(_currentActivities.isEmpty
                    ? 'Start or record activity'
                    : _currentActivities.map((item) => item.title).join(' · ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _navigate(3))),
      if (_pendingCount > 0)
        ListTile(
            leading: const Icon(Icons.link_off),
            title: Text('$_pendingCount activities need a link'),
            onTap: () => _navigate(3)),
      Wrap(spacing: 10, runSpacing: 10, children: [
        OutlinedButton.icon(
            onPressed: _editTask,
            icon: const Icon(Icons.add_task),
            label: const Text('New task')),
        OutlinedButton.icon(
            onPressed: _capture,
            icon: const Icon(Icons.bookmark_add_outlined),
            label: const Text('Save for later')),
        OutlinedButton.icon(
            onPressed: widget.onCheckIn ?? _checkIn,
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Check in')),
      ]),
      if (_work != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.flag_outlined),
          title: const Text('Work since midnight'),
          subtitle: Text(
              'Finished entries · overlapping time counted once\nSchedule adherence · ${_aligned.inHours}h ${_aligned.inMinutes % 60}m aligned'),
          trailing: Text(
              '${_finishedWork.inHours}h ${_finishedWork.inMinutes % 60}m',
              style: Theme.of(context).textTheme.titleMedium),
          onTap: widget.onReview,
        ),
      _heading('Scheduled now'),
      if (current.isEmpty) _empty('Nothing scheduled at this time.'),
      if (_blocks
              .where((b) => b.start.isAfter(now) && b.latestStart == null)
              .firstOrNull
          case final next?)
        Text(
            'Next fixed commitment · ${TimeOfDay.fromDateTime(next.start).format(context)} · ${_title(next.taskId)}'),
      for (final b in current)
        if (_planned.containsKey(b.taskId) && _options != null)
          BlockGuidance(_store as SQLitePilotStore, _owners[b.taskId]!,
              _planned[b.taskId]!, _options!, session,
              startBreak: _startBreak, key: ValueKey(b.id))
        else
          _blockTile(b),
      _heading('Up next'),
      if (upcoming.isEmpty)
        _empty('Your schedule is open for the rest of today.'),
      ...upcoming.map(_blockTile),
      _heading('Plan your day',
          action: TextButton(
              onPressed: () => _navigate(2), child: const Text('Calendar'))),
      OutlinedButton.icon(
          onPressed: _editBlock,
          icon: const Icon(Icons.event_available),
          label: const Text('Schedule a task')),
    ]);
  }

  String _remaining(DateTime end, DateTime now) {
    final seconds = end.difference(now).inSeconds;
    if (seconds <= 0) return 'Break ended';
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')} remaining';
  }

  Future<String?> _chooseTask(String title) async {
    if (widget.organization != null) {
      final org = await widget.organization!.snapshot();
      if (!mounted) return null;
      final result = await showObjectSelector(context,
          title: title,
          organization: org,
          multiple: false,
          allowedKinds: const {OrganizationKind.task},
          objects: [
            for (final task in _availableTasks)
              SelectableObject(
                  ref: ObjectRef(OrganizationKind.task, task.id),
                  title: task.title,
                  subtitle: task.description)
          ],
          onCreate: (_) => _editTask());
      return result?.firstOrNull?.id;
    }
    return showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          if (_availableTasks.isEmpty)
            const Padding(
                padding: EdgeInsets.all(20),
                child: Text('Create an active task first.')),
          ..._availableTasks.map((task) => SimpleDialogOption(
              onPressed: () => Navigator.pop(context, task.id),
              child: Text(task.title))),
        ],
      ),
    );
  }

  Future<void> _startWork() async {
    final id = await _chooseTask('What are you working on?');
    if (id == null || !mounted) return;
    await _perform(() => _store.startSession(
        PilotSession(id: newId(), taskId: id, startedAt: DateTime.now())));
  }

  Future<void> _startBreak() async {
    final session = _currentSession;
    if (session?.mode == 'break') return;
    final duration = await showDialog<int>(
        context: context,
        builder: (context) =>
            SimpleDialog(title: const Text('Take a break'), children: [
              for (final minutes in [5, 10, 15, 30])
                SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, minutes),
                    child: Text('$minutes minutes')),
            ]));
    if (duration == null || !mounted) return;
    String? breakTaskId;
    try {
      final settings =
          await widget.loadReviewSettings?.call() ?? const ReviewSettings();
      if (!mounted) return;
      final approved = _tasks
          .where((task) =>
              !task.archived &&
              (settings.breakTaskIds.contains(task.id) ||
                  settings.breakCategories.contains(task.category)))
          .toList();
      if (approved.isNotEmpty) {
        final selection = await showDialog<String>(
            context: context,
            builder: (context) => SimpleDialog(
                  title: const Text('Choose a break activity'),
                  children: [
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(context, ''),
                        child: const Text('No specific activity')),
                    for (final task in approved)
                      SimpleDialogOption(
                          onPressed: () => Navigator.pop(context, task.id),
                          child: Text(task.title)),
                  ],
                ));
        if (selection == null || !mounted) return;
        breakTaskId = selection.isEmpty ? null : selection;
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not read Break List: $error')));
      }
      return;
    }
    final source = _store;
    final tracking = widget.tracking ??
        (source is SQLitePilotStore ? source.tracking : null);
    final active = await tracking?.currentActivities() ?? _currentActivities;
    if (!mounted) return;
    final selected = await chooseEndings(context, tracking, active,
        title: 'Start break', showTime: false);
    if (selected == null || !mounted) return;
    final now = DateTime.now();
    final next = PilotSession(
        id: newId(),
        taskId: breakTaskId,
        startedAt: now,
        mode: 'break',
        resumeTaskId: session?.taskId,
        plannedEnd: now.add(Duration(minutes: duration)));
    await _perform(() async {
      if (source is SQLitePilotStore) {
        await source.startSession(next, endIds: selected.ids);
      } else {
        await source.startSession(next);
      }
      if (mounted) unawaited(_checkPending(transition: true));
    });
  }

  Future<void> _resume() async {
    final id = _currentSession?.resumeTaskId;
    if (id == null) return _startWork();
    await _perform(() => _store.startSession(
        PilotSession(id: newId(), taskId: id, startedAt: DateTime.now())));
  }

  Future<void> _stopWork() async {
    final session = _currentSession;
    if (session == null) return;
    final stop = DateTime.now();
    final draft = PilotLog(
        id: newId(),
        taskId: session.taskId,
        title: session.mode == 'break' && session.taskId == null
            ? 'Break'
            : _title(session.taskId),
        start: session.startedAt,
        end: stop,
        context: session.mode,
        sessionId: session.id);
    await _perform(() => _store.stopSession(stop));
    if (mounted) await _editLog(log: draft);
  }

  Widget _taskPage() {
    final today = _day(DateTime.now());
    bool dueMatches(PilotTask task) {
      final due = task.dueAt;
      if (_dueFilter == 'No deadline') return due == null;
      if (_dueFilter == 'Overdue') {
        return due != null && due.isBefore(DateTime.now());
      }
      if (_dueFilter == 'Next 7 days') {
        return due != null &&
            !due.isBefore(today) &&
            due.isBefore(DateTime(today.year, today.month, today.day + 7));
      }
      return true;
    }

    final tasks = _tasks
        .where((task) =>
            !task.archived &&
            (_showCompleted || !task.effectiveCompleted) &&
            (_categoryFilter == null ||
                (_organization?.categoryMatches(
                        ObjectRef(OrganizationKind.task, task.id),
                        _categoryFilter!) ??
                    (task.category == _categoryFilter))) &&
            (_tagFilter == null ||
                (_organization?.tagMatches(
                        ObjectRef(OrganizationKind.task, task.id),
                        _tagFilter!) ??
                    task.tags.contains(_tagFilter))) &&
            (_priorityFilter == null || task.priority == _priorityFilter) &&
            dueMatches(task) &&
            task.title.toLowerCase().contains(_search.toLowerCase()))
        .toList();
    tasks.sort((a, b) {
      if (a.effectiveCompleted != b.effectiveCompleted) {
        return a.effectiveCompleted ? 1 : -1;
      }
      if (_taskSort == 'Title') {
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      }
      if (_taskSort == 'Priority') return b.priority.compareTo(a.priority);
      return (a.dueAt ?? DateTime(9999)).compareTo(b.dueAt ?? DateTime(9999));
    });
    final inbox = _captures
        .where((capture) => !capture.dismissed && capture.taskId == null)
        .toList();
    return _lazyPage(
        'tasks',
        [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('To-do')),
              ButtonSegment(value: true, label: Text('Inbox'))
            ],
            selected: {_inbox},
            onSelectionChanged: (value) => setState(() => _inbox = value.first),
          ),
          const SizedBox(height: 16),
          if (_inbox) ...[
            FilledButton.icon(
                onPressed: _capture,
                icon: const Icon(Icons.add),
                label: const Text('Save idea')),
            if (inbox.isEmpty) _empty('Your inbox is clear.'),
          ] else ...[
            TextField(
                controller: _searchController,
                onChanged: (value) => setState(() => _search = value),
                decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search tasks',
                    border: OutlineInputBorder())),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  child: FilledButton.icon(
                      onPressed: _editTask,
                      icon: const Icon(Icons.add),
                      label: const Text('New task'))),
              const SizedBox(width: 8),
              FilterChip(
                  label: const Text('Completed'),
                  selected: _showCompleted,
                  onSelected: (value) =>
                      setState(() => _showCompleted = value)),
            ]),
            Wrap(spacing: 7, runSpacing: 7, children: [
              _filterChip(
                  'Category',
                  _categoryFilter,
                  _organization?.categories.map((item) => item.id).toList() ??
                      _tasks
                          .map((task) => task.category)
                          .where((value) => value.isNotEmpty)
                          .toSet()
                          .toList(),
                  (value) => setState(() => _categoryFilter = value),
                  display: _organization?.categoryPath),
              _filterChip(
                  'Tag',
                  _tagFilter,
                  _organization?.tags.map((item) => item.id).toList() ??
                      _tasks.expand((task) => task.tags).toSet().toList(),
                  (value) => setState(() => _tagFilter = value),
                  display: _organization == null
                      ? null
                      : (id) =>
                          _organization!.tags
                              .where((t) => t.id == id)
                              .firstOrNull
                              ?.title ??
                          'Unknown tag'),
              _filterChip(
                  'Priority',
                  _priorityFilter?.toString(),
                  ['0', '1', '2', '3'],
                  (value) => setState(() => _priorityFilter =
                      value == null ? null : int.parse(value))),
              _filterChip(
                  'Due',
                  _dueFilter == 'Any deadline' ? null : _dueFilter,
                  ['Overdue', 'Next 7 days', 'No deadline'],
                  (value) =>
                      setState(() => _dueFilter = value ?? 'Any deadline')),
              _filterChip('Sort', _taskSort, ['Deadline', 'Priority', 'Title'],
                  (value) => setState(() => _taskSort = value ?? 'Deadline')),
              TextButton(
                  onPressed: () => setState(() {
                        _categoryFilter = null;
                        _tagFilter = null;
                        _priorityFilter = null;
                        _dueFilter = 'Any deadline';
                        _taskSort = 'Deadline';
                      }),
                  child: const Text('Clear filters')),
            ]),
            if (tasks.isEmpty) _empty('No matching tasks.'),
          ],
        ],
        _inbox ? inbox.length : tasks.length,
        (index) =>
            _inbox ? _captureTile(inbox[index]) : _taskTile(tasks[index]));
  }

  Widget _captureTile(PilotCapture capture) => Card(
        key: ValueKey(capture.id),
        child: ListTile(
          title: Text(capture.title),
          subtitle: Text(_date(capture.createdAt)),
          trailing: PopupMenuButton<String>(
            onSelected: (choice) {
              if (choice == 'convert') _editTask(capture: capture);
              if (choice == 'dismiss') {
                _perform(() => _store.saveCapture(PilotCapture(
                    id: capture.id,
                    title: capture.title,
                    createdAt: capture.createdAt,
                    dismissed: true)));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'convert', child: Text('Create task')),
              PopupMenuItem(value: 'dismiss', child: Text('Dismiss')),
            ],
          ),
        ),
      );

  Widget _filterChip(String label, String? selected, List<String> choices,
      ValueChanged<String?> onChanged,
      {String Function(String)? display}) {
    return ActionChip(
        label: Text(selected == null
            ? label
            : '$label: ${display?.call(selected) ?? selected}'),
        avatar: const Icon(Icons.arrow_drop_down),
        onPressed: () async {
          final result = await showDialog<String>(
              context: context,
              builder: (context) => SimpleDialog(title: Text(label), children: [
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(context, ''),
                        child: const Text('Any')),
                    ...choices.map((value) => SimpleDialogOption(
                        onPressed: () => Navigator.pop(context, value),
                        child: Text(display?.call(value) ?? value))),
                  ]));
          if (result != null && mounted) {
            onChanged(result.isEmpty ? null : result);
          }
        });
  }

  Widget _taskTile(PilotTask task) => Card(
        key: ValueKey(task.id),
        child: ListTile(
          leading: Checkbox(
              value: task.effectiveCompleted,
              onChanged: task.actionCompletion
                  ? (_) => _showSteps(task)
                  : (value) => _perform(() => _store
                      .saveTask(_copyTask(task, completed: value ?? false)))),
          title: Text(task.title),
          subtitle: task.steps.isEmpty && !task.completed
              ? const Text('Draft · add actions')
              : task.dueAt != null
                  ? Text('Due ${_date(task.dueAt!)}')
                  : task.purpose.isNotEmpty
                      ? Text(task.purpose)
                      : null,
          onTap: () => _editTask(task: task),
          trailing: PopupMenuButton<String>(
            onSelected: (option) {
              if (option == 'shared') _sharedEditor(task.id);
              if (option == 'schedule') _editBlock(taskId: task.id);
              if (option == 'log') _editLog(taskId: task.id);
              if (option == 'archive') {
                _perform(
                    () => _store.saveTask(_copyTask(task, archived: true)));
              }
              if (option == 'steps') _showSteps(task);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                  value: 'shared', child: Text('Shared definition & Work')),
              PopupMenuItem(value: 'schedule', child: Text('Schedule')),
              PopupMenuItem(value: 'log', child: Text('Log time')),
              PopupMenuItem(value: 'steps', child: Text('Actions')),
              PopupMenuItem(value: 'archive', child: Text('Archive')),
            ],
          ),
        ),
      );

  PilotTask _copyTask(PilotTask task,
          {bool? completed,
          bool? archived,
          List<PilotStep>? steps,
          bool? actionCompletion}) =>
      PilotTask(
          id: task.id,
          title: task.title,
          description: task.description,
          purpose: task.purpose,
          priority: task.priority,
          dueAt: task.dueAt,
          completed: completed ?? task.completed,
          archived: archived ?? task.archived,
          category: task.category,
          tags: task.tags,
          steps: steps ?? task.steps,
          actionCompletion: actionCompletion ?? task.actionCompletion);

  Future<void> _showSteps(PilotTask task) async {
    final steps = List<PilotStep>.from(task.steps);
    var automatic = task.actionCompletion;
    final save = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, local) => AlertDialog(
                  title: Text(task.title),
                  content: SizedBox(
                      width: 380,
                      child: SingleChildScrollView(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        SwitchListTile(
                            title: const Text(
                                'Complete when required actions are done'),
                            value: automatic,
                            onChanged: (value) =>
                                local(() => automatic = value)),
                        for (var i = 0; i < steps.length; i++)
                          CheckboxListTile(
                              title: Text(steps[i].title),
                              subtitle: Text(
                                  steps[i].required ? 'Required' : 'Optional'),
                              value: steps[i].completed,
                              onChanged: (value) => local(() {
                                    final old = steps[i];
                                    steps[i] = PilotStep(
                                        id: old.id,
                                        title: old.title,
                                        required: old.required,
                                        sourceId: old.sourceId,
                                        parentId: old.parentId,
                                        completed: value ?? false);
                                  })),
                        OutlinedButton.icon(
                            icon: const Icon(Icons.add),
                            label: const Text('Add action'),
                            onPressed: () async {
                              final fields = await _editFields(
                                  'Add action', {'Action': ''},
                                  requiredField: 'Action');
                              if (fields != null) {
                                local(() => steps.add(PilotStep(
                                    id: newId(), title: fields['Action']!)));
                              }
                            }),
                      ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: automatic && requiredLeafSteps(steps).isEmpty
                            ? null
                            : () => Navigator.pop(context, true),
                        child: const Text('Save')),
                  ],
                )));
    if (save == true && mounted) {
      await _perform(() => _store.saveTask(
          _copyTask(task, steps: steps, actionCompletion: automatic)));
    }
  }

  Future<SelectableObject?> _editTask(
      {PilotTask? task, PilotCapture? capture}) async {
    final id = task?.id ?? newId();
    final ref = ObjectRef(OrganizationKind.task, id);
    final org = await widget.organization?.snapshot();
    var assignment = org?.assignmentFor(ref);
    if (!mounted) return null;
    final fields = await _editFields(
        task == null ? 'New task' : 'Edit task',
        {
          'Title': task?.title ?? capture?.title ?? '',
          if (task == null) 'Action to perform': capture?.title ?? '',
          'Description': task?.description ?? '',
          'Purpose': task?.purpose ?? '',
          if (org == null) 'Category': task?.category ?? '',
          if (org == null)
            'Tags (comma separated)': task?.tags.join(', ') ?? '',
          'Priority (0–3)': (task?.priority ?? 0).toString(),
          'Due date (YYYY-MM-DD, optional)':
              task?.dueAt?.toLocal().toIso8601String().split('T').first ?? '',
        },
        requiredField: 'Title',
        additional: org == null
            ? null
            : (update) => OrganizationFields(
                snapshot: org,
                value: assignment!,
                onChanged: (value) => update(() => assignment = value)));
    if (fields == null || !mounted) return null;
    final priority = int.tryParse(fields['Priority (0–3)']!);
    final dueText = fields['Due date (YYYY-MM-DD, optional)']!;
    final due =
        dueText.isEmpty ? null : DateTime.tryParse('${dueText}T23:59:59');
    if (priority == null ||
        priority < 0 ||
        priority > 3 ||
        (dueText.isNotEmpty && due == null)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Specify priority 0–3 and a valid due date.')));
      return null;
    }
    try {
      final next = PilotTask(
          id: id,
          title: fields['Title']!,
          description: fields['Description']!,
          purpose: fields['Purpose']!,
          category: org == null
              ? fields['Category']!
              : org.categories
                      .where((c) => c.id == assignment?.categoryId)
                      .firstOrNull
                      ?.title ??
                  '',
          priority: priority,
          dueAt: due,
          completed: task?.completed ?? false,
          archived: task?.archived ?? false,
          tags: org == null
              ? fields['Tags (comma separated)']!
                  .split(',')
                  .map((tag) => tag.trim())
                  .where((tag) => tag.isNotEmpty)
                  .toSet()
                  .toList()
              : org.tags
                  .where((t) => assignment!.tagIds.contains(t.id))
                  .map((t) => t.title)
                  .toList(),
          actionCompletion: task?.actionCompletion ?? false,
          steps: task?.steps ??
              [
                if (fields['Action to perform']!.isNotEmpty)
                  PilotStep(id: newId(), title: fields['Action to perform']!)
              ]);
      if (capture == null) {
        await _store.saveTask(next);
      } else {
        await _store.convertCapture(capture.id, next);
      }
      if (assignment != null) {
        await widget.organization?.saveAssignment(assignment!);
      }
      return SelectableObject(
          ref: ref, title: next.title, subtitle: next.description);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not save task: $error')));
      }
      return null;
    }
  }

  Future<void> _capture() async {
    final fields = await _editFields('Save for later', {'Idea': ''},
        requiredField: 'Idea');
    if (fields == null || !mounted) return;
    await _perform(() => _store.saveCapture(PilotCapture(
        id: newId(), title: fields['Idea']!, createdAt: DateTime.now())));
  }

  Future<Map<String, String>?> _editFields(
      String title, Map<String, String> fields,
      {String? requiredField, Widget Function(StateSetter)? additional}) async {
    final values = Map<String, String>.from(fields);
    return showDialog<Map<String, String>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, localSetState) => AlertDialog(
                  title: Text(title),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final entry in fields.entries)
                      Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: TextFormField(
                            initialValue: entry.value,
                            decoration: InputDecoration(labelText: entry.key),
                            autofocus: entry.key == fields.keys.first,
                            onChanged: (value) => localSetState(
                                () => values[entry.key] = value.trim()),
                          )),
                    if (additional != null) additional(localSetState),
                  ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: requiredField != null &&
                                (values[requiredField]?.trim().isEmpty ?? true)
                            ? null
                            : () => Navigator.pop(context, values),
                        child: const Text('Save')),
                  ],
                )));
  }

  Widget _calendar() {
    final date = _calendarDate;
    final start = _calendarMode == 1
        ? DateTime(date.year, date.month, date.day - (date.weekday - 1))
        : _calendarMode == 2
            ? DateTime(date.year, date.month)
            : _day(date);
    final count = _calendarMode == 1
        ? 7
        : _calendarMode == 2
            ? DateTime(date.year, date.month + 1, 0).day
            : 1;
    return _page('calendar', [
      if (_store is SQLitePilotStore)
        Wrap(spacing: 8, children: [
          FilledButton.icon(
              icon: const Icon(Icons.dashboard_customize_outlined),
              label: const Text('Build day'),
              onPressed: () => _buildDay(_calendarDate)),
          TextButton(
              onPressed: () => _buildDay(_calendarDate, copy: true),
              child: const Text('Copy day')),
          TextButton(
              onPressed: () => _buildDay(_calendarDate, template: true),
              child: const Text('Apply template'))
        ]),
      SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('Day')),
            ButtonSegment(value: 1, label: Text('Week')),
            ButtonSegment(value: 2, label: Text('Month')),
          ],
          selected: {
            _calendarMode
          },
          onSelectionChanged: (value) =>
              setState(() => _calendarMode = value.first)),
      const SizedBox(height: 12),
      _dateBar(
          date,
          (direction) => setState(() {
                _calendarDate = _calendarMode == 2
                    ? DateTime(date.year, date.month + direction)
                    : DateTime(date.year, date.month,
                        date.day + direction * (_calendarMode == 1 ? 7 : 1));
              }),
          () => setState(() => _calendarDate = DateTime.now())),
      FilledButton.icon(
          onPressed: _editBlock,
          icon: const Icon(Icons.add),
          label: const Text('Add time block')),
      SwitchListTile(
          title: const Text('Agenda view'),
          value: _calendarAgenda,
          onChanged: (value) => setState(() => _calendarAgenda = value)),
      if (!_calendarAgenda)
        CalendarGrid(
          date: date,
          mode: _calendarMode,
          blocks: _blocks,
          titleFor: _title,
          completedFor: (id) => _task(id)?.effectiveCompleted ?? false,
          onOpen: _openBlock,
          onDay: (day) => setState(() {
            _calendarDate = day;
            _calendarMode = 0;
          }),
          onAdd: (time) => _editBlock(initial: time),
        ),
      if (_calendarAgenda)
        for (var index = 0; index < count; index++) ...[
          _heading(_date(DateTime(start.year, start.month, start.day + index))),
          ..._blocksFor(DateTime(start.year, start.month, start.day + index))
              .map(_blockTile),
          if (_blocksFor(DateTime(start.year, start.month, start.day + index))
              .isEmpty)
            _empty('No scheduled work'),
        ],
    ]);
  }

  List<PilotBlock> _blocksFor(DateTime date) => _blocks
      .where(
          (block) => _overlaps(block.start, block.latestEnd ?? block.end, date))
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));

  Widget _dateBar(
          DateTime date, ValueChanged<int> change, VoidCallback today) =>
      Row(children: [
        IconButton(
            onPressed: () => change(-1),
            tooltip: 'Previous',
            icon: const Icon(Icons.chevron_left)),
        Expanded(
            child: Text(_date(date),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium)),
        IconButton(
            onPressed: () => change(1),
            tooltip: 'Next',
            icon: const Icon(Icons.chevron_right)),
        TextButton(onPressed: today, child: const Text('Today')),
      ]);

  Widget _blockTile(PilotBlock block) => Card(
          child: ListTile(
        leading: const Icon(Icons.schedule),
        title: Text(_title(block.taskId)),
        subtitle: Text(
            '${_plannedWork(block)}${block.contextLabel}${block.unrestricted ? ' · Free choice' : ''}\n${block.latestStart == null && block.latestEnd == null ? _range(block.start, block.end) : 'Start ${_range(block.start, block.latestStart ?? block.start)} · End ${_range(block.end, block.latestEnd ?? block.end)}'}'),
        onTap: () => _openBlock(block),
      ));

  Future<DateTime?> _pickDateTime(DateTime initial, {String? zoneId}) async {
    final zone = zoneId ?? widget.zoneId;
    DateTime civil = initial.toLocal();
    if (zone != null) {
      try {
        initializeCalendarTime();
        civil = tz.TZDateTime.from(initial, tz.getLocation(zone));
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not open time zone: $error')));
        }
        return null;
      }
    }
    if (!mounted) return null;
    final day = await showDatePicker(
        context: context,
        initialDate: DateTime(civil.year, civil.month, civil.day),
        firstDate: DateTime(2000),
        lastDate: DateTime(2100));
    if (day == null || !mounted) return null;
    var initialTime = TimeOfDay.fromDateTime(civil);
    while (mounted) {
      final picked = await showTimePicker(
          context: context,
          initialTime: initialTime,
          helpText: zone == null ? 'Enter time' : 'Enter time in $zone');
      if (picked == null || !mounted) return null;
      initialTime = picked;
      if (zone == null) {
        return DateTime(
            day.year, day.month, day.day, picked.hour, picked.minute);
      }
      try {
        final resolved =
            resolveWallTime(zone, day, picked.hour * 60 + picked.minute);
        if (resolved.isGap) {
          await showDialog<void>(
              context: context,
              builder: (context) => AlertDialog(
                      title: const Text('That time does not exist'),
                      content: Text(
                          'The clock changes in $zone at this time. Choose another time.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Choose again'))
                      ]));
          continue;
        }
        FoldChoice? fold;
        if (resolved.isRepeated) {
          fold = await showDialog<FoldChoice>(
              context: context,
              builder: (context) => SimpleDialog(
                      title: const Text('This time occurs twice'),
                      children: [
                        for (var i = 0; i < resolved.candidates.length; i++)
                          SimpleDialogOption(
                              onPressed: () => Navigator.pop(
                                  context,
                                  i == 0
                                      ? FoldChoice.earlier
                                      : FoldChoice.later),
                              child: Text(
                                  '${i == 0 ? 'Earlier' : 'Later'} · ${resolved.candidates[i].abbreviation} ${resolved.candidates[i].offsetLabel}')),
                      ]));
          if (fold == null || !mounted) return null;
        }
        return resolved.choose(fold: fold).toLocal();
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Could not resolve local time: $error')));
        }
        return null;
      }
    }
    return null;
  }

  Future<void> _editBlock(
      {String? taskId, PilotBlock? block, DateTime? initial}) async {
    final id =
        block?.taskId ?? taskId ?? await _chooseTask('Schedule which task?');
    if (id == null || !mounted) return;
    final flexible = await showDialog<bool>(
        context: context,
        builder: (context) =>
            SimpleDialog(title: const Text('Schedule timing'), children: [
              SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Fixed times')),
              SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Flexible start and end ranges')),
            ]));
    if (flexible == null || !mounted) return;
    final zone = block?.zoneId ?? widget.zoneId;
    final date = await _pickDateTime(initial ?? block?.start ?? _calendarDate,
        zoneId: zone);
    if (date == null || !mounted) return;
    final end = await _pickDateTime(
        block?.end ?? date.add(const Duration(hours: 1)),
        zoneId: zone);
    if (end == null || !mounted) return;
    DateTime? latestStart, latestEnd;
    if (flexible) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Choose latest possible start.')));
      latestStart =
          await _pickDateTime(block?.latestStart ?? date, zoneId: zone);
      if (latestStart == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Choose latest possible end.')));
      latestEnd = await _pickDateTime(block?.latestEnd ?? end, zoneId: zone);
      if (latestEnd == null || !mounted) return;
    }
    if (!end.isAfter(date) ||
        (latestStart?.isBefore(date) ?? false) ||
        (latestEnd?.isBefore(end) ?? false) ||
        (latestStart != null &&
            latestEnd != null &&
            !latestEnd.isAfter(latestStart))) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('End must follow start.')));
      return;
    }
    var contextLabel = block?.contextLabel ?? 'Work';
    final allowedTasks = {...?block?.allowedTaskIds};
    final allowedCategories = {...?block?.allowedCategories};
    final categories = _tasks
        .map((task) => task.category)
        .where((category) => category.isNotEmpty)
        .toSet()
        .union(allowedCategories)
        .toList()
      ..sort();
    var unrestricted = block?.unrestricted ?? false;
    final approved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, local) => AlertDialog(
                  title: const Text('Schedule context'),
                  content: SizedBox(
                      width: 400,
                      child: SingleChildScrollView(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                            TextFormField(
                                initialValue: contextLabel,
                                decoration: const InputDecoration(
                                    labelText: 'Context label',
                                    hintText:
                                        'Work, Free time, Morning routine…'),
                                onChanged: (value) =>
                                    local(() => contextLabel = value.trim())),
                            SwitchListTile(
                                title: const Text('Allow any activity'),
                                subtitle: const Text(
                                    'Use for unrestricted free time.'),
                                value: unrestricted,
                                onChanged: (value) =>
                                    local(() => unrestricted = value)),
                            if (!unrestricted) ...[
                              const Text('Additional allowed tasks'),
                              for (final task in _tasks.where((task) =>
                                  task.id != id &&
                                  (!task.archived ||
                                      allowedTasks.contains(task.id))))
                                CheckboxListTile(
                                    title: Text(task.title),
                                    value: allowedTasks.contains(task.id),
                                    onChanged: (value) => local(() =>
                                        value == true
                                            ? allowedTasks.add(task.id)
                                            : allowedTasks.remove(task.id))),
                              const Text('Allowed categories'),
                              for (final category in categories)
                                CheckboxListTile(
                                    title: Text(category),
                                    value: allowedCategories.contains(category),
                                    onChanged: (value) => local(() => value ==
                                            true
                                        ? allowedCategories.add(category)
                                        : allowedCategories.remove(category))),
                            ],
                          ]))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: contextLabel.isEmpty
                            ? null
                            : () => Navigator.pop(context, true),
                        child: const Text('Save time block')),
                  ],
                )));
    if (approved != true || !mounted) return;
    await _perform(() => _store.saveBlock(PilotBlock(
        id: block?.id ?? newId(),
        taskId: id,
        start: date,
        end: end,
        latestStart: latestStart,
        latestEnd: latestEnd,
        contextLabel: contextLabel,
        allowedTaskIds: allowedTasks.toList(),
        allowedCategories: allowedCategories.toList(),
        unrestricted: unrestricted,
        zoneId: zone)));
  }

  Widget _logPage() {
    final dateBar = _dateBar(
      _logDate,
      (direction) => _selectLogDay(
          DateTime(_logDate.year, _logDate.month, _logDate.day + direction)),
      () => _selectLogDay(DateTime.now()),
    );
    if (_logLoading) {
      return _page('log', [dateBar, const LinearProgressIndicator()]);
    }
    if (_logError != null) {
      return _page('log', [
        dateBar,
        Text(_logError!),
        TextButton(
            onPressed: () => _refreshLogs(reset: true),
            child: const Text('Retry')),
      ]);
    }
    final logs = _logs
        .where(
            (log) => _overlaps(log.start, log.latestEnd ?? log.end, _logDate))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final exactLogs = logs.where((log) => !_approximateLog(log)).toList();
    final approximateCount = logs.length - exactLogs.length;
    final start = _day(_logDate);
    final end = _nextDay(_logDate);
    DateTime clippedStart(PilotLog log) =>
        log.start.isBefore(start) ? start : log.start;
    DateTime clippedEnd(PilotLog log) => log.end.isAfter(end) ? end : log.end;
    final total = exactLogs.fold<int>(
        0,
        (sum, log) =>
            sum + clippedEnd(log).difference(clippedStart(log)).inMinutes);
    var elapsed = 0;
    var coveredUntil = start;
    for (final log in exactLogs) {
      final from = clippedStart(log).isAfter(coveredUntil)
          ? clippedStart(log)
          : coveredUntil;
      final to = clippedEnd(log);
      if (to.isAfter(from)) {
        elapsed += to.difference(from).inMinutes;
        coveredUntil = to;
      }
    }
    return _page('log', [
      dateBar,
      Card(
          child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recorded activity',
                      style: Theme.of(context).textTheme.titleMedium),
                  Text('$elapsed min',
                      style: Theme.of(context).textTheme.headlineMedium),
                  Text('$total activity-minutes, including overlaps'),
                  if (approximateCount > 0)
                    Text(
                        '$approximateCount approximate entries excluded from exact totals.')
                ],
              ))),
      FilledButton.icon(
          onPressed: _editLog,
          icon: const Icon(Icons.add),
          label: const Text('Add log entry')),
      _heading('Entries'),
      if (logs.isEmpty) _empty('Nothing recorded for this day.'),
      ...logs.map((log) => Card(
              child: ListTile(
            title: Text(log.title),
            subtitle: Text(_logTimingLabel(log)),
            onTap: () => _editLog(log: log),
            trailing: const Icon(Icons.chevron_right),
          ))),
      _heading('Check-ins',
          action: TextButton(
              onPressed: widget.onCheckIn ?? _checkIn,
              child: const Text('Check in'))),
      ..._checkIns
          .where((checkIn) => _day(checkIn.createdAt) == _day(_logDate))
          .map((checkIn) => ListTile(
              title: Text(
                  checkIn.activity.isEmpty ? 'Check-in' : checkIn.activity),
              subtitle:
                  Text('${_time(checkIn.createdAt)} · Next: ${checkIn.next}'))),
    ]);
  }

  bool _approximateLog(PilotLog log) =>
      (log.latestStart != null && log.latestStart != log.start) ||
      (log.latestEnd != null && log.latestEnd != log.end);

  String _logTimingLabel(PilotLog log) {
    final lines = <String>[
      if (_approximateLog(log))
        'Start ${_range(log.start, log.latestStart ?? log.start)} · End ${_range(log.end, log.latestEnd ?? log.end)}'
      else
        _range(log.start, log.end),
      if (log.fixedDurationSeconds != null)
        'Duration ${(log.fixedDurationSeconds! / 60).toStringAsFixed(log.fixedDurationSeconds! % 60 == 0 ? 0 : 2)} min',
      if (log.taskId != null && _title(log.taskId) != log.title)
        'Task: ${_title(log.taskId)}',
    ];
    return lines.join('\n');
  }

  // Date/time controls operate at minute granularity. Retain the initial exact
  // instant when the user accepts its existing minute so a notes-only edit does
  // not silently truncate seconds or change a duration captured by voice.
  Future<DateTime?> _pickLogTime(DateTime initial) async {
    final picked = await _pickDateTime(initial);
    if (picked == null) return null;
    return picked.millisecondsSinceEpoch ~/ 60000 ==
            initial.millisecondsSinceEpoch ~/ 60000
        ? initial
        : picked;
  }

  Future<void> _editLog({String? taskId, PilotLog? log}) async {
    if (widget.tracking != null) {
      final now = DateTime.now();
      final times = log == null
          ? await shortcuts(_store, widget.tracking!)
          : <String, DateTime>{};
      if (!mounted) return;
      final result = await editActivityLog(context,
          store: _store,
          times: times,
          onSharedChange: _refresh,
          startInstead: log != null
              ? null
              : (item) => confirmStart(context, widget.tracking!, [item]),
          choose: _chooseLogSubjects,
          start: log?.start ?? now.subtract(const Duration(minutes: 15)),
          end: log?.end ?? now,
          existing: log,
          initial: taskId == null
              ? null
              : LogSubject(_title(taskId), taskId: taskId),
          mode: _currentSession?.mode ?? 'active',
          title: log == null ? 'Log past activity' : 'Edit activity');
      if (result != null && mounted) {
        await _perform(() => _store.saveLog(result));
      }
      return;
    }
    var id = log?.taskId ?? taskId;
    final now = DateTime.now();
    final initialStart =
        log?.start ?? now.subtract(const Duration(minutes: 15));
    final initialEnd = log?.end ?? now;
    final activity = TextEditingController(
        text: log?.title ?? (id == null ? '' : _title(id)));
    final notes = TextEditingController(text: log?.notes ?? '');
    final duration = TextEditingController(
        text: log?.fixedDurationSeconds != null
            ? (log!.fixedDurationSeconds! / 60).toString()
            : '15');
    var mode = log?.fixedDurationSeconds != null
        ? 'Duration + start'
        : (log?.latestStart != null || log?.latestEnd != null)
            ? 'Approximate ranges'
            : 'Exact';
    var uncertainStart = log?.latestStart != null;
    var uncertainEnd = log?.latestEnd != null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      builder: (dialogContext) => StatefulBuilder(
          builder: (context, local) => AlertDialog(
                title: const Text('Record actual activity'),
                content: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  DropdownButtonFormField<String>(
                    value: id ?? '',
                    isExpanded: true,
                    decoration: const InputDecoration(
                        labelText: 'Linked task (optional)'),
                    items: [
                      const DropdownMenuItem(
                          value: '', child: Text('No linked task')),
                      for (final task
                          in _tasks.where((t) => !t.archived || t.id == id))
                        DropdownMenuItem(
                            value: task.id,
                            child: Text(task.title,
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (value) => local(() {
                      final prior = id;
                      id = value == '' ? null : value;
                      if (id != null &&
                          (activity.text.trim().isEmpty ||
                              (prior != null &&
                                  activity.text == _title(prior)))) {
                        activity.text = _title(id);
                      }
                    }),
                  ),
                  TextField(
                      controller: activity,
                      decoration: const InputDecoration(labelText: 'Activity'),
                      onChanged: (_) => local(() {})),
                  TextField(
                      controller: notes,
                      decoration: const InputDecoration(labelText: 'Notes')),
                  DropdownButtonFormField<String>(
                    value: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Timing'),
                    items: const [
                      'Exact',
                      'Approximate ranges',
                      'Duration + start',
                      'Duration + end'
                    ]
                        .map((v) => DropdownMenuItem(
                            value: v,
                            child: Text(v, overflow: TextOverflow.ellipsis)))
                        .toList(),
                    onChanged: (value) => local(() {
                      mode = value!;
                      if (mode == 'Approximate ranges' &&
                          !uncertainStart &&
                          !uncertainEnd) {
                        uncertainStart = true;
                        uncertainEnd = true;
                      }
                    }),
                  ),
                  if (mode.startsWith('Duration'))
                    TextField(
                        controller: duration,
                        decoration: const InputDecoration(
                            labelText: 'Duration (minutes)'),
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        onChanged: (_) => local(() {})),
                  if (mode == 'Approximate ranges' ||
                      mode == 'Duration + start')
                    SwitchListTile(
                        title: const Text('Uncertain start'),
                        value: uncertainStart,
                        onChanged: (v) => local(() => uncertainStart = v)),
                  if (mode == 'Approximate ranges' || mode == 'Duration + end')
                    SwitchListTile(
                        title: const Text('Uncertain end'),
                        value: uncertainEnd,
                        onChanged: (v) => local(() => uncertainEnd = v)),
                ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: activity.text.trim().isEmpty
                          ? null
                          : () => Navigator.pop(dialogContext, true),
                      child: const Text('Save')),
                ],
              )),
    );
    final approved = await navigator.push(route);
    await route.completed;
    final title = activity.text.trim(), memo = notes.text.trim();
    final minutes = double.tryParse(duration.text.trim());
    activity.dispose();
    notes.dispose();
    duration.dispose();
    if (approved != true || !mounted) return;
    int? fixedSeconds;
    if (mode.startsWith('Duration')) {
      if (minutes == null ||
          !minutes.isFinite ||
          minutes <= 0 ||
          minutes * 60 < 1 ||
          minutes * 60 > 1000000000) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Enter a positive duration in minutes.')));
        return;
      }
      fixedSeconds = (minutes * 60).round();
    }
    DateTime? start, end, latestStart, latestEnd;
    if (mode == 'Duration + end') {
      end = await _pickLogTime(initialEnd);
      if (end == null || !mounted) return;
      if (uncertainEnd) {
        latestEnd = await _pickLogTime(log?.latestEnd ?? end);
        if (latestEnd == null || !mounted) return;
        latestStart = latestEnd.subtract(Duration(seconds: fixedSeconds!));
      }
      start = end.subtract(Duration(seconds: fixedSeconds!));
    } else {
      start = await _pickLogTime(initialStart);
      if (start == null || !mounted) return;
      if (mode != 'Exact' && uncertainStart) {
        latestStart = await _pickLogTime(log?.latestStart ?? start);
        if (latestStart == null || !mounted) return;
      }
      if (mode == 'Duration + start') {
        end = start.add(Duration(seconds: fixedSeconds!));
        latestEnd = latestStart?.add(Duration(seconds: fixedSeconds));
      } else {
        end = await _pickLogTime(initialEnd);
        if (end == null || !mounted) return;
        if (mode == 'Approximate ranges' && uncertainEnd) {
          latestEnd = await _pickLogTime(log?.latestEnd ?? end);
          if (latestEnd == null || !mounted) return;
        }
      }
    }
    final resolvedStart = start;
    final resolvedEnd = end;
    try {
      validateInterval(resolvedStart, resolvedEnd,
          latestStart: latestStart,
          latestEnd: latestEnd,
          fixedSeconds: fixedSeconds);
    } on ArgumentError catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(error.message?.toString() ?? 'Invalid time interval.')));
      return;
    }
    await _perform(() => _store.saveLog(PilotLog(
        id: log?.id ?? newId(),
        taskId: id,
        title: title,
        notes: memo,
        start: resolvedStart,
        end: resolvedEnd,
        latestStart: latestStart,
        latestEnd: latestEnd,
        fixedDurationSeconds: fixedSeconds,
        sessionId: log?.sessionId,
        context: log?.context ?? _currentSession?.mode ?? 'active')));
  }

  Future<void> _checkIn() async {
    final fields = await _editFields('Check in', {
      'What have you done?': '',
      'What will you do next?': '',
      'Physical energy (0–10)': '',
      'Mental energy (0–10)': '',
      'Stress (0–10)': '',
      'Notes or reason for changing plans': '',
    });
    if (fields == null || !mounted) return;
    int? energy(String key) => int.tryParse(fields[key]!);
    for (final key in [
      'Physical energy (0–10)',
      'Mental energy (0–10)',
      'Stress (0–10)'
    ]) {
      if (fields[key]!.isNotEmpty &&
          (energy(key) == null || energy(key)! < 0 || energy(key)! > 10)) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Energy and stress must be between 0 and 10.')));
        return;
      }
    }
    await _perform(() => _store.saveCheckIn(PilotCheckIn(
        id: newId(),
        createdAt: DateTime.now(),
        activity: fields['What have you done?']!,
        next: fields['What will you do next?']!,
        physicalEnergy: energy('Physical energy (0–10)'),
        mentalEnergy: energy('Mental energy (0–10)'),
        stress: energy('Stress (0–10)'),
        notes: fields['Notes or reason for changing plans']!)));
  }

  void _showDirectory() {
    final links = <FeatureLink>[
      FeatureLink('Today', 'Dashboard', Icons.today, () => _navigate(0)),
      FeatureLink('Tracking', 'Daily activity log and sleep', Icons.history,
          () => _navigate(3),
          keywords: 'wake bedtime current activities log past just finished'),
      FeatureLink('Tracking', 'Check in', Icons.fact_check_outlined,
          widget.onCheckIn ?? _checkIn),
      FeatureLink('Tracking', 'Start work', Icons.play_arrow, _startWork),
      if (_currentSession != null)
        FeatureLink(
            'Tracking', 'Take a break', Icons.coffee_outlined, _startBreak),
      FeatureLink(
          'Planning', 'Calendar', Icons.calendar_month, () => _navigate(2)),
      if (widget.onTemplates != null)
        FeatureLink('Planning', 'Schedule templates',
            Icons.view_timeline_outlined, widget.onTemplates!),
      FeatureLink('Organization', 'Tasks and inbox', Icons.checklist,
          () => _navigate(1)),
      FeatureLink(
          'Organization', 'New task', Icons.add_task, () => _editTask()),
      FeatureLink(
          'Organization', 'Save for later', Icons.bookmark_outline, _capture),
      if (widget.onOrganization != null)
        FeatureLink('Organization', 'Categories and tags',
            Icons.category_outlined, widget.onOrganization!),
      if (widget.onPlan != null)
        FeatureLink(
            'Direction',
            'Life plan, goals, focus lists, activities and actions',
            Icons.flag_outlined,
            widget.onPlan!),
      if (widget.onInsights != null)
        FeatureLink('Insights', 'Time, productivity, sleep and energy analysis',
            Icons.insights, widget.onInsights!),
      if (widget.onReview != null)
        FeatureLink('Insights', 'Daily review and break list',
            Icons.rate_review_outlined, widget.onReview!),
      if (widget.onVoice != null)
        FeatureLink(
            'Assistance', 'Voice interaction', Icons.mic_none, widget.onVoice!),
      if (widget.onAlarms != null)
        FeatureLink('Assistance', 'Alarms and check-in presets', Icons.alarm,
            widget.onAlarms!),
      FeatureLink('Assistance', 'New reminder', Icons.add_alarm, _editReminder),
      FeatureLink('System', 'Settings', Icons.settings_outlined, _showSettings),
      if (widget.onBackup != null)
        FeatureLink('System', 'Backup and restore', Icons.backup_outlined,
            widget.onBackup!),
    ];
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => FeatureDirectory(title: 'All features', links: links)));
  }

  void _showSettings() {
    if (widget.tracking != null) {
      final links = <FeatureLink>[
        FeatureLink(
            'Activity tracking',
            'Activity log settings',
            Icons.history,
            () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => TrackingSettingsHome(store: widget.tracking!))),
            keywords:
                'waking day calendar day timeline interval compact time proportional quick capture reminders overlap'),
        if (widget.onAppearance != null)
          FeatureLink('Display', 'Appearance', Icons.palette_outlined,
              widget.onAppearance!,
              keywords: 'dark light colors'),
        if (widget.onDeviceSettings != null)
          FeatureLink('Device features', 'Alarm and microphone permissions',
              Icons.shield_outlined, widget.onDeviceSettings!),
        if (widget.onVoice != null)
          FeatureLink('Device features', 'Voice interaction', Icons.mic_none,
              widget.onVoice!),
        if (widget.onAlarms != null)
          FeatureLink('Reminders', 'Alarm and check-in presets', Icons.alarm,
              widget.onAlarms!),
        if (widget.onReview != null)
          FeatureLink('Productivity', 'Daily review and break list',
              Icons.rate_review_outlined, widget.onReview!),
        if (widget.onOrganization != null)
          FeatureLink('Organization', 'Categories and tags',
              Icons.category_outlined, widget.onOrganization!),
        FeatureLink(
            'Reminders', 'New reminder', Icons.add_alarm, _editReminder),
        if (widget.onBackup != null)
          FeatureLink('Data', 'Backup and restore', Icons.backup_outlined,
              widget.onBackup!),
      ];
      Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => FeatureDirectory(
              title: 'Settings', links: links, closeOnSelect: false)));
      return;
    }
    Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
              appBar: AppBar(title: const Text('Settings')),
              body: ListView(padding: const EdgeInsets.all(20), children: [
                if (widget.onAppearance != null)
                  ListTile(
                      leading: const Icon(Icons.palette_outlined),
                      title: const Text('Appearance'),
                      subtitle: const Text('Light, dark and color scheme'),
                      onTap: widget.onAppearance),
                Text('Device features',
                    style: Theme.of(context).textTheme.titleLarge),
                if (widget.onDeviceSettings != null)
                  ListTile(
                      title: const Text('Alarm and microphone permissions'),
                      leading: const Icon(Icons.shield_outlined),
                      onTap: widget.onDeviceSettings),
                ListTile(
                    leading: const Icon(Icons.mic_none),
                    title: const Text('Voice interaction'),
                    subtitle: Text(widget.onVoice == null
                        ? 'Voice is not available in this build.'
                        : 'Open voice controls from Today.')),
                Text('Reminders',
                    style: Theme.of(context).textTheme.titleLarge),
                if (widget.onAlarms != null)
                  ListTile(
                      leading: const Icon(Icons.alarm),
                      title: const Text('Alarm and check-in presets'),
                      onTap: widget.onAlarms),
                if (widget.onReview != null)
                  ListTile(
                      leading: const Icon(Icons.insights),
                      title: const Text('Daily review and break list'),
                      onTap: widget.onReview),
                if (widget.onBackup != null)
                  ListTile(
                      leading: const Icon(Icons.backup_outlined),
                      title: const Text('Backup and restore'),
                      onTap: widget.onBackup),
                ListTile(
                    leading: const Icon(Icons.add_alarm),
                    title: const Text('New reminder'),
                    onTap: () {
                      Navigator.pop(context);
                      _editReminder();
                    }),
                for (final reminder in _reminders)
                  ListTile(
                      title: Text(reminder.title),
                      subtitle: Text(_date(reminder.dueAt))),
                const Text(
                    'Reminder delivery depends on the device notification and alarm permissions.'),
              ])),
        ));
  }

  Future<void> _editReminder() async {
    final fields = await _editFields(
        'New reminder',
        {
          'Message': '',
          'Repeat interval in minutes (optional)': '',
        },
        requiredField: 'Message');
    if (fields == null || !mounted) return;
    final intervalText = fields['Repeat interval in minutes (optional)']!;
    final interval = int.tryParse(intervalText);
    if (intervalText.isNotEmpty && (interval == null || interval <= 0)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Repeat interval must be a positive number.')));
      return;
    }
    final due =
        await _pickDateTime(DateTime.now().add(const Duration(minutes: 5)));
    if (due == null || !mounted) return;
    await _perform(() => _store.saveReminder(PilotReminder(
        id: newId(),
        title: fields['Message']!,
        dueAt: due,
        intervalMinutes: interval)));
  }
}
