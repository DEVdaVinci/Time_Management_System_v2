import 'dart:async';
import 'package:flutter/material.dart';
import '../data/planning_store.dart';
import '../data/review_store.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/planning.dart';
import '../domain/review.dart';

class ReviewHome extends StatefulWidget {
  const ReviewHome(
      {super.key,
      required this.store,
      required this.pilot,
      required this.planning});
  final ReviewStore store;
  final PilotStore pilot;
  final PlanningStore planning;
  @override
  State<ReviewHome> createState() => _ReviewHomeState();
}

class _ReviewHomeState extends State<ReviewHome> {
  List<PilotLog> logs = [];
  List<PilotTask> tasks = [];
  List<LogAssessment> assessments = [];
  List<StateSample> samples = [];
  List<Goal> goals = [];
  ReviewSettings settings = const ReviewSettings();
  late DateTime day;
  StreamSubscription<void>? _pilot, _review, _planning;
  int _revision = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    day = DateTime(now.year, now.month, now.day);
    _pilot = widget.pilot.changes.listen((_) => _refresh());
    _review = widget.store.changes.listen((_) => _refresh());
    _planning = widget.planning.changes.listen((_) => _refresh());
    _refresh();
  }

  @override
  void dispose() {
    _pilot?.cancel();
    _review?.cancel();
    _planning?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    try {
      final nextReviews =
          await widget.store.refreshAssessments(widget.pilot, widget.planning);
      final nextLogs = await widget.pilot.logs(),
          nextTasks = await widget.pilot.tasks();
      final nextSamples = await widget.store.samples(),
          nextSettings = await widget.store.settings();
      final nextGoals = await widget.planning.goals();
      if (!mounted || revision != _revision) return;
      setState(() {
        logs = nextLogs;
        tasks = nextTasks;
        assessments = nextReviews;
        samples = nextSamples;
        settings = nextSettings;
        goals = nextGoals;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  String _duration(Duration d) => '${d.inHours}h ${d.inMinutes.remainder(60)}m';
  String _clock(DateTime at) => MaterialLocalizations.of(context)
      .formatTimeOfDay(TimeOfDay.fromDateTime(at));

  @override
  Widget build(BuildContext context) {
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    final totals = reviewTotals(day, tomorrow, logs, assessments, tasks);
    final reviews = {for (final a in assessments) a.logId: a};
    final todaysLogs = logs.where((l) =>
        l.start.isBefore(tomorrow) && (l.latestEnd ?? l.end).isAfter(day));
    final todaysSamples =
        samples.where((s) => !s.at.isBefore(day) && s.at.isBefore(tomorrow));
    final date = MaterialLocalizations.of(context).formatFullDate(day);
    return Scaffold(
        appBar: AppBar(title: const Text('Daily review'), actions: [
          IconButton(
              tooltip: 'Review settings and Break List',
              icon: const Icon(Icons.settings),
              onPressed: _editSettings),
        ]),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(16), children: [
                if (_error != null)
                  ListTile(
                      title: Text(_error!),
                      trailing: IconButton(
                          icon: const Icon(Icons.refresh),
                          onPressed: _refresh)),
                Row(children: [
                  IconButton(
                      tooltip: 'Previous day',
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () => setState(() =>
                          day = DateTime(day.year, day.month, day.day - 1))),
                  Expanded(child: Text(date, textAlign: TextAlign.center)),
                  IconButton(
                      tooltip: 'Next day',
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () => setState(() => day = tomorrow)),
                ]),
                Card(
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Elapsed observed time',
                                  style:
                                      Theme.of(context).textTheme.labelLarge),
                              Text(_duration(totals.elapsed),
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium),
                              Text(
                                  'Activity duration with overlap: ${_duration(totals.activityTime)}'),
                              for (final entry in totals.byAdherence.entries)
                                ListTile(
                                    dense: true,
                                    title: Text(entry.key.name),
                                    trailing: Text(_duration(entry.value))),
                              if (totals.approximateEntries > 0)
                                Text(
                                    '${totals.approximateEntries} approximate entries excluded from exact totals.'),
                              if (totals.byCategory.isNotEmpty) const Divider(),
                              for (final entry in totals.byCategory.entries)
                                ListTile(
                                    dense: true,
                                    title: Text(entry.key),
                                    trailing: Text(_duration(entry.value))),
                            ]))),
                Row(children: [
                  const Expanded(child: Text('Energy and state')),
                  TextButton.icon(
                      icon: const Icon(Icons.add),
                      label: const Text('Record'),
                      onPressed: _recordState)
                ]),
                for (final sample in todaysSamples)
                  ListTile(
                      title: Text(_clock(sample.at)),
                      subtitle: Text(
                          'Physical ${sample.physical ?? '—'} · Mental ${sample.mental ?? '—'} · Stress ${sample.stress ?? '—'}\n${sample.reason}')),
                const Divider(),
                Text('Observed activity',
                    style: Theme.of(context).textTheme.titleLarge),
                if (todaysLogs.isEmpty)
                  const ListTile(title: Text('No activity recorded.')),
                for (final log in todaysLogs)
                  Card(
                      child: ListTile(
                          title: Text(log.title),
                          subtitle: Text(
                              '${_clock(log.start)} – ${_clock(log.end)}\n'
                              '${reviews[log.id]?.override?.name ?? reviews[log.id]?.segments.map((s) => s.adherence.name).toSet().join(' / ') ?? 'Pending'}'),
                          trailing: reviews[log.id]?.needsReview == true
                              ? const Icon(Icons.flag_outlined)
                              : const Icon(Icons.chevron_right),
                          onTap: reviews.containsKey(log.id)
                              ? () => _reviewAssessment(log, reviews[log.id]!)
                              : null)),
              ]));
  }

  Future<void> _reviewAssessment(PilotLog log, LogAssessment review) async {
    final reason = TextEditingController(text: review.reason);
    var override = review.override;
    final goalOverrides = {...review.goalOverrides};
    final effects = <String, Contribution>{
      for (final s in review.segments) ...s.goalEffects
    };
    await _dialog(
        'Review ${log.title}',
        (update) => [
              for (final s in review.segments)
                ListTile(
                    title: Text(
                        '${_clock(s.start)} – ${_clock(s.end)} · ${s.adherence.name}'),
                    subtitle: Text(
                        '${s.reason}\n${s.blockIds.map((id) => 'Block $id').join(', ')}')),
              DropdownButtonFormField<Adherence?>(
                  value: override,
                  decoration:
                      const InputDecoration(labelText: 'Correct adherence'),
                  items: [
                    const DropdownMenuItem(
                        value: null, child: Text('Use assessment')),
                    ...Adherence.values.where((a) => a != Adherence.mixed).map(
                        (a) => DropdownMenuItem(value: a, child: Text(a.name)))
                  ],
                  onChanged: (v) => update(() => override = v)),
              TextField(
                  controller: reason,
                  decoration: const InputDecoration(
                      labelText: 'Why change or deviate?'),
                  maxLines: 2),
              const SizedBox(height: 12),
              const Text('Goal contribution'),
              for (final goal in goals.where((g) => effects.containsKey(g.id)))
                DropdownButtonFormField<Contribution>(
                    value: goalOverrides[goal.id] ?? effects[goal.id],
                    decoration: InputDecoration(labelText: goal.title),
                    items: Contribution.values
                        .map((c) =>
                            DropdownMenuItem(value: c, child: Text(c.name)))
                        .toList(),
                    onChanged: (v) =>
                        update(() => goalOverrides[goal.id] = v!)),
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Return to plan')),
            ], () async {
      if ((override != null ||
              goalOverrides.containsValue(Contribution.regression)) &&
          reason.text.trim().isEmpty) {
        throw ArgumentError('Enter the reason for the correction.');
      }
      await widget.store.markReviewed(review,
          override: override,
          clearOverride: override == null,
          reason: reason.text.trim(),
          goalOverrides: goalOverrides);
    });
    reason.dispose();
  }

  Future<void> _editSettings() async {
    var mode = settings.mode;
    final selectedTasks = settings.breakTaskIds.toSet();
    final selectedCategories = settings.breakCategories.toSet();
    final categories = tasks
        .map((t) => t.category)
        .where((c) => c.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    await _dialog(
        'Review and break settings',
        (update) => [
              DropdownButtonFormField<DeviationMode>(
                  value: mode,
                  decoration:
                      const InputDecoration(labelText: 'Deviation prompts'),
                  items: const [
                    DropdownMenuItem(
                        value: DeviationMode.immediate,
                        child: Text('Immediately')),
                    DropdownMenuItem(
                        value: DeviationMode.checkIn,
                        child: Text('At check-ins')),
                    DropdownMenuItem(
                        value: DeviationMode.off, child: Text('Disabled')),
                  ],
                  onChanged: (v) => update(() => mode = v!)),
              const SizedBox(height: 12),
              const Text('Approved break activities'),
              for (final task in tasks.where((t) => !t.archived))
                CheckboxListTile(
                    title: Text(task.title),
                    value: selectedTasks.contains(task.id),
                    onChanged: (v) => update(() {
                          if (v == true) {
                            selectedTasks.add(task.id);
                          } else {
                            selectedTasks.remove(task.id);
                          }
                        })),
              const Text('Approved categories'),
              for (final category in categories)
                CheckboxListTile(
                    title: Text(category),
                    value: selectedCategories.contains(category),
                    onChanged: (v) => update(() {
                          if (v == true) {
                            selectedCategories.add(category);
                          } else {
                            selectedCategories.remove(category);
                          }
                        })),
            ],
        () => widget.store.saveSettings(ReviewSettings(
            mode: mode,
            breakTaskIds: selectedTasks.toList(),
            breakCategories: selectedCategories.toList())));
  }

  Future<void> _recordState() async {
    final physical = TextEditingController(),
        mental = TextEditingController(),
        stress = TextEditingController();
    final reason = TextEditingController(), notes = TextEditingController();
    final id = newId(), at = DateTime.now();
    int? value(TextEditingController c) {
      if (c.text.trim().isEmpty) return null;
      final result = int.tryParse(c.text);
      if (result == null || result < 0 || result > 10) {
        throw ArgumentError('Use whole numbers between 0 and 10.');
      }
      return result;
    }

    Widget rating(TextEditingController c, String label) => TextField(
        controller: c,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: '$label (0–10, optional)'));
    await _dialog(
        'Record energy and state',
        (_) => [
              rating(physical, 'Physical energy'),
              rating(mental, 'Mental energy'),
              rating(stress, 'Stress'),
              TextField(
                  controller: reason,
                  decoration:
                      const InputDecoration(labelText: 'Reason or context')),
              TextField(
                  controller: notes,
                  decoration: const InputDecoration(labelText: 'Notes')),
            ], () async {
      final p = value(physical), m = value(mental), s = value(stress);
      if (p == null &&
          m == null &&
          s == null &&
          reason.text.trim().isEmpty &&
          notes.text.trim().isEmpty) {
        throw ArgumentError('Enter at least one observation.');
      }
      await widget.store.saveSample(StateSample(
          id: id,
          at: at,
          physical: p,
          mental: m,
          stress: s,
          reason: reason.text.trim(),
          notes: notes.text.trim()));
    });
    for (final controller in [physical, mental, stress, reason, notes]) {
      controller.dispose();
    }
  }

  Future<void> _dialog(
      String title,
      List<Widget> Function(void Function(VoidCallback)) fields,
      Future<void> Function() save) async {
    String? error;
    var saving = false;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: Text(title),
                  content: SizedBox(
                      width: 480,
                      child: SingleChildScrollView(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                            if (error != null)
                              Text(error!,
                                  style: TextStyle(
                                      color:
                                          Theme.of(context).colorScheme.error)),
                            ...fields(update)
                          ]))),
                  actions: [
                    TextButton(
                        onPressed:
                            saving ? null : () => Navigator.pop(dialogContext),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: saving
                            ? null
                            : () async {
                                update(() {
                                  saving = true;
                                  error = null;
                                });
                                try {
                                  await save();
                                  if (dialogContext.mounted) {
                                    Navigator.pop(dialogContext);
                                  }
                                } catch (e) {
                                  if (dialogContext.mounted) {
                                    update(() {
                                      saving = false;
                                      error = e.toString();
                                    });
                                  }
                                }
                              },
                        child: const Text('Save'))
                  ],
                )));
    await navigator.push(route);
    await route.completed;
  }
}
