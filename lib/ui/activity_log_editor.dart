import 'package:flutter/material.dart';

import '../domain/pilot_store.dart';
import 'log_time_field.dart';
import '../data/sqlite_pilot_store.dart';
import '../data/tracking_store.dart';
import '../domain/tracking.dart';
import 'shared_object.dart';

Future<Map<String, DateTime>> shortcuts(
    PilotStore store, TrackingStore tracking) async {
  final now = DateTime.now();
  final session =
      (await store.sessions()).where((s) => s.endedAt == null).firstOrNull;
  final current = await tracking.currentActivities();
  final last = current.isEmpty ? await tracking.lastLogEnd(now) : null;
  return {
    if (session != null) 'Session start': session.startedAt,
    if (current.isNotEmpty) 'Earliest activity': current.first.startedAt,
    if (last != null) 'Last log end': last
  };
}

class StartShortcuts extends StatelessWidget {
  const StartShortcuts(this.options, this.pick, {super.key});
  final Map<String, DateTime> options;
  final ValueChanged<DateTime> pick;
  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Wrap(spacing: 6, children: [
      for (final e in {'Now': now, ...options}.entries)
        ActionChip(
            label: Text(
                '${e.key} · ${DateUtils.isSameDay(e.value, now) ? '' : '${MaterialLocalizations.of(context).formatShortDate(e.value)} '}${TimeOfDay.fromDateTime(e.value).format(context)}'),
            onPressed: () => pick(e.key == 'Now' ? DateTime.now() : e.value))
    ]);
  }
}

class LogSubject {
  const LogSubject(this.title,
      {this.taskId, this.definitionId, this.notes = ''});
  final String title;
  final String? taskId, definitionId;
  final String notes;
  bool get provisional => taskId == null && definitionId == null;
}

typedef ChooseLogSubjects = Future<List<LogSubject>?> Function(
    BuildContext context, bool multiple);

/// The same editor serves manual recording, the previous-activity shortcut,
/// and corrections. Both ends are editable even when prefilled.
Future<PilotLog?> editActivityLog(
  BuildContext context, {
  required ChooseLogSubjects choose,
  required DateTime start,
  required DateTime end,
  PilotLog? existing,
  CurrentActivity? running,
  PilotStore? store,
  TrackingStore? tracking,
  Map<String, DateTime> times = const {},
  Future<bool> Function(CurrentActivity)? startInstead,
  Future<void> Function()? onSharedChange,
  LogSubject? initial,
  String mode = 'active',
  String title = 'Log past activity',
}) =>
    showDialog<PilotLog>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ActivityLogEditor(
            running: running,
            store: store,
            tracking: tracking,
            times: times,
            startInstead: startInstead,
            onSharedChange: onSharedChange,
            choose: choose,
            start: start,
            end: end,
            existing: existing,
            initial: initial,
            mode: mode,
            title: title));

class _ActivityLogEditor extends StatefulWidget {
  const _ActivityLogEditor(
      {this.running,
      this.store,
      this.tracking,
      required this.times,
      this.startInstead,
      this.onSharedChange,
      required this.choose,
      required this.start,
      required this.end,
      this.existing,
      this.initial,
      required this.mode,
      required this.title});
  final CurrentActivity? running;
  final PilotStore? store;
  final TrackingStore? tracking;
  final Map<String, DateTime> times;
  final Future<bool> Function(CurrentActivity)? startInstead;
  final Future<void> Function()? onSharedChange;
  final ChooseLogSubjects choose;
  final DateTime start, end;
  final PilotLog? existing;
  final LogSubject? initial;
  final String mode, title;
  @override
  State<_ActivityLogEditor> createState() => _ActivityLogEditorState();
}

class _ActivityLogEditorState extends State<_ActivityLogEditor> {
  final _form = GlobalKey<FormState>();
  late DateTime _start, _end, _latestStart, _latestEnd;
  int _startRevision = 0;
  late LogSubject? _subject;
  late final TextEditingController _title, _notes, _duration;
  late bool _approximateStart, _approximateEnd;
  late final TextEditingController _performed;
  bool? _customTitle;
  List<String> get _performedSteps => _performed.text
      .split('\n')
      .map((step) => step.trim())
      .where((step) => step.isNotEmpty)
      .toList();
  String? _error;
  late CurrentActivity? _expected = widget.running;
  bool _finish = false, _busy = false;
  bool get _open => widget.running != null && !_finish;
  bool get _instead =>
      widget.existing == null &&
      widget.running == null &&
      widget.startInstead != null &&
      !_end.isAfter(_start) &&
      !(_approximateEnd && _latestEnd.isAfter(_start));
  SharedObject? _shared;
  Future<void> _resolve() async {
    final store = widget.store;
    final id = _subject?.taskId ?? _subject?.definitionId;
    if (store is! SQLitePilotStore || id == null) return;
    final object = (await sharedObjects(store))[id];
    if (mounted && id == (_subject?.taskId ?? _subject?.definitionId)) {
      setState(() => _shared = object);
    }
  }

  Future<void> _editShared() async {
    final store = widget.store;
    final old = _shared;
    if (store is! SQLitePilotStore || old == null) return;
    final result = await editShared(context, store, old);
    if (result == null || !mounted) return;
    setState(() {
      if (_customTitle != true && _title.text == old.title) {
        _title.text = result.title;
      }
      if (_expected != null &&
          (_expected!.definitionId ?? _expected!.taskId) == old.id) {
        final last = _expected!;
        _expected = CurrentActivity(
            id: last.id,
            title: last.customTitle != true && last.title == old.title
                ? result.title
                : last.title,
            customTitle: last.customTitle,
            performedSteps: last.performedSteps,
            startedAt: last.startedAt,
            context: last.context,
            notes: last.notes,
            taskId: result.subject.taskId,
            definitionId: result.subject.definitionId);
      }
      _shared = result;
      _subject = result.subject;
    });
    await widget.onSharedChange?.call();
  }

  @override
  void initState() {
    super.initState();
    final log = widget.existing;
    _start = log?.start ?? widget.start;
    _end = log?.end ?? widget.end;
    _latestStart = log?.latestStart ?? _start;
    _latestEnd = log?.latestEnd ?? _end;
    _approximateStart = log?.latestStart != null;
    _approximateEnd = log?.latestEnd != null;
    _subject = log == null
        ? widget.initial
        : LogSubject(log.title,
            taskId: log.taskId, definitionId: log.definitionId);
    _customTitle = log?.customTitle ?? widget.running?.customTitle;
    _performed = TextEditingController(
        text: (log?.performedSteps ??
                widget.running?.performedSteps ??
                const <String>[])
            .join('\n'));
    _title = TextEditingController(text: _subject?.title ?? '');
    _notes = TextEditingController(
        text:
            log?.notes ?? widget.running?.notes ?? widget.initial?.notes ?? '');
    _resolve();
    _duration = TextEditingController();
    _syncDuration();
  }

  bool _manualDuration = false;

  void _syncDuration() {
    _manualDuration = false;
    final millis = _end.difference(_start).inMilliseconds;
    final minutes = millis / Duration.millisecondsPerMinute;
    _duration.text = minutes == minutes.roundToDouble()
        ? minutes.toInt().toString()
        : minutes.toStringAsFixed(millis.abs() < 1000 ? 5 : 2);
  }

  void _setStart(DateTime value) => setState(() {
        _start = value;
        if (_latestStart.isBefore(value)) _latestStart = value;
        _syncDuration();
      });

  void _setEnd(DateTime value) => setState(() {
        _end = value;
        if (_latestEnd.isBefore(value)) _latestEnd = value;
        _syncDuration();
      });

  void _durationChanged(String text) {
    _manualDuration = true;
    final amount = double.tryParse(text);
    if (amount == null ||
        !amount.isFinite ||
        amount < 0.5 / 60 ||
        amount > 10000000) {
      return;
    }
    setState(() {
      _start = _end.subtract(Duration(seconds: (amount * 60).round()));
      if (_latestStart.isBefore(_start)) _latestStart = _start;
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_form.currentState?.validate() != true) return;
    if (_instead || widget.running != null) {
      if (_start.isAfter(DateTime.now())) {
        setState(
            () => _error = 'A running activity cannot start in the future.');
        return;
      }
      if (_finish && (!_end.isAfter(_start) || _end.isAfter(DateTime.now()))) {
        setState(() =>
            _error = 'Choose an end after the start and no later than now.');
        return;
      }
      final original = _expected;
      final current = CurrentActivity(
          id: original?.id ?? newId(),
          title: _title.text.trim(),
          notes: _notes.text.trim(),
          performedSteps: _performedSteps,
          customTitle: _customTitle,
          context: original?.context ?? widget.mode,
          taskId: _subject?.taskId,
          definitionId: _subject?.definitionId,
          startedAt: _start);
      setState(() => _busy = true);
      try {
        if (original == null) {
          if (!await widget.startInstead!(current)) {
            if (mounted) setState(() => _busy = false);
            return;
          }
        } else {
          await widget.tracking!
              .correctCurrent(original, current, end: _finish ? _end : null);
        }
        if (mounted) Navigator.pop(context);
      } catch (e) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = e.toString();
          });
        }
      }
      return;
    }
    if (!_end.isAfter(_start) && !_approximateEnd && !_approximateStart) {
      setState(() => _error = 'End must follow start.');
      return;
    }
    final latestStart = _approximateStart ? _latestStart : null;
    final latestEnd = _approximateEnd ? _latestEnd : null;
    final existing = widget.existing;
    final fixed = existing != null &&
            existing.start == _start &&
            existing.end == _end &&
            existing.latestStart == latestStart &&
            existing.latestEnd == latestEnd
        ? existing.fixedDurationSeconds
        : null;
    try {
      validateInterval(_start, _end,
          latestStart: latestStart, latestEnd: latestEnd, fixedSeconds: fixed);
    } catch (_) {
      setState(() => _error =
          'End must follow start, and approximate ranges must be valid.');
      return;
    }
    Navigator.pop(
        context,
        PilotLog(
            id: existing?.id ?? newId(),
            taskId: _subject?.taskId,
            definitionId: _subject?.definitionId,
            title: _title.text.trim(),
            notes: _notes.text.trim(),
            performedSteps: _performedSteps,
            customTitle: _customTitle,
            start: _start,
            end: _end,
            latestStart: latestStart,
            latestEnd: latestEnd,
            fixedDurationSeconds: fixed,
            context: existing?.context ?? widget.mode,
            sessionId: existing?.sessionId));
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !_busy,
      child: AbsorbPointer(absorbing: _busy, child: _editor(context)));

  Widget _editor(BuildContext context) => AlertDialog(
          title: Text(widget.title),
          content: SizedBox(
              width: 420,
              child: Form(
                  key: _form,
                  child: SingleChildScrollView(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                        OutlinedButton.icon(
                            icon: const Icon(Icons.link),
                            label: Text(_shared?.title ??
                                (_subject?.provisional == false
                                    ? _subject!.title
                                    : 'Choose task, activity or action')),
                            onPressed: () async {
                              final selected =
                                  await widget.choose(context, false);
                              if (selected != null &&
                                  selected.isNotEmpty &&
                                  mounted) {
                                setState(() {
                                  _shared = null;
                                  _subject = selected.single;
                                  _resolve();
                                  if (_customTitle != true) {
                                    _title.text = _subject!.title;
                                  }
                                });
                              }
                            }),
                        if (_shared != null) ...[
                          Text('${_shared!.kind} · ${_shared!.work}'),
                          TextButton(
                              onPressed: _editShared,
                              child: const Text('Edit shared definition')),
                          if (_shared!.steps.isNotEmpty)
                            ExpansionTile(
                                title: const Text('Usual steps'),
                                children: [
                                  for (final step in _shared!.steps)
                                    ListTile(title: Text(step))
                                ]),
                        ],
                        TextFormField(
                            controller: _title,
                            onChanged: (text) {
                              final linked = _shared?.title ?? _subject?.title;
                              _customTitle = _subject?.provisional == false &&
                                      text.trim() != linked
                                  ? true
                                  : null;
                            },
                            decoration: InputDecoration(
                                labelText: _subject?.provisional == false
                                    ? 'Log title'
                                    : 'Quick capture title',
                                helperText: _subject?.provisional == false
                                    ? null
                                    : 'Link to an object later'),
                            validator: (value) =>
                                value == null || value.trim().isEmpty
                                    ? 'Enter a title or select an object'
                                    : null),
                        if (_subject?.provisional == false)
                          Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                  onPressed: () => setState(() {
                                        _subject = null;
                                        _shared = null;
                                      }),
                                  child: const Text('Remove link'))),
                        const SizedBox(height: 8),
                        LogTimeField(
                            label: 'Start',
                            key: ValueKey(_startRevision),
                            value: _start,
                            onChanged: _setStart),
                        if (widget.existing == null)
                          StartShortcuts(widget.times, (v) {
                            _startRevision++;
                            _setStart(v);
                          }),
                        if (widget.running != null)
                          SwitchListTile(
                              title: const Text('Finish activity'),
                              value: _finish,
                              onChanged: (v) => setState(() {
                                    _finish = v;
                                    if (v) _setEnd(DateTime.now());
                                  })),
                        if (!_open)
                          LogTimeField(
                              label: 'End', value: _end, onChanged: _setEnd),
                        if (!_open &&
                            !_instead &&
                            (_manualDuration ||
                                _end.isAfter(_start) ||
                                !_approximateEnd))
                          TextFormField(
                              controller: _duration,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              decoration: const InputDecoration(
                                  labelText: 'Duration (minutes)',
                                  helperText:
                                      'Editing duration moves the start time'),
                              validator: (value) {
                                // The displayed duration is a rounded hint. Validate
                                // exact and approximate bounds separately unless typed.
                                if (!_manualDuration) return null;
                                final n = double.tryParse(value ?? '');
                                return n != null &&
                                        n.isFinite &&
                                        n >= 0.5 / 60 &&
                                        n <= 10000000
                                    ? null
                                    : 'Enter a positive duration';
                              },
                              onChanged: _durationChanged),
                        if (widget.running == null) ...[
                          SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Approximate start'),
                              value: _approximateStart,
                              onChanged: (value) => setState(() {
                                    _approximateStart = value;
                                    if (_latestStart.isBefore(_start)) {
                                      _latestStart = _start;
                                    }
                                  })),
                          if (_approximateStart)
                            LogTimeField(
                                label: 'Latest possible start',
                                value: _latestStart,
                                onChanged: (value) =>
                                    setState(() => _latestStart = value)),
                          SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Approximate end'),
                              value: _approximateEnd,
                              onChanged: (value) => setState(() {
                                    _approximateEnd = value;
                                    if (_latestEnd.isBefore(_end)) {
                                      _latestEnd = _end;
                                    }
                                  })),
                          if (_approximateEnd)
                            LogTimeField(
                                label: 'Latest possible end',
                                value: _latestEnd,
                                onChanged: (value) =>
                                    setState(() => _latestEnd = value)),
                        ],
                        TextField(
                            controller: _notes,
                            decoration: const InputDecoration(
                                labelText: 'Notes (optional)'),
                            maxLines: 2),
                        TextField(
                            controller: _performed,
                            decoration: const InputDecoration(
                                labelText: 'Steps performed',
                                hintText: 'One step per line'),
                            maxLines: 4,
                            minLines: 1),
                        if (_error != null)
                          Text(_error!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                      ])))),
          actions: [
            TextButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: _busy ? null : _save,
                child: Text(_instead ? 'Start instead' : 'Save'))
          ]);

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    _performed.dispose();
    _duration.dispose();
    super.dispose();
  }
}

class EndMark extends StatelessWidget {
  const EndMark(this.title, this.selected, this.toggle, {super.key});
  final String title;
  final bool selected;
  final VoidCallback? toggle;
  @override
  Widget build(BuildContext context) => Semantics(
      checked: selected,
      label: 'End $title',
      enabled: toggle != null,
      child: IconButton(
          tooltip: toggle == null
              ? 'Continues at this start time'
              : selected
                  ? 'Continue $title'
                  : 'End $title at transition',
          onPressed: toggle,
          icon: selected
              ? Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle, color: Colors.red.shade700),
                  child: const Icon(Icons.close, color: Colors.white, size: 19))
              : Icon(Icons.circle_outlined,
                  color: Theme.of(context).disabledColor)));
}

typedef StartDecision = ({DateTime at, Set<String> ids});

Future<StartDecision?> chooseEndings(BuildContext context,
    TrackingStore? tracking, List<CurrentActivity> current,
    {String title = 'Start activity',
    bool showTime = true,
    DateTime? initial,
    Map<String, DateTime> times = const {},
    bool? defaultEnd}) async {
  if (current.isEmpty && !showTime) {
    return (at: initial ?? DateTime.now(), ids: <String>{});
  }
  final end =
      defaultEnd ?? (await tracking?.preferences())?.defaultEndCurrent ?? true;
  if (!context.mounted) return null;
  final form = GlobalKey<FormState>();
  var at = initial ?? DateTime.now();
  int shortcut = 0;
  final ids = <String>{if (end) ...current.map((e) => e.id)};
  return showDialog<StartDecision>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
            final eligible = current
                .where((e) => e.startedAt.isBefore(at))
                .map((e) => e.id)
                .toSet();
            ids.retainAll(eligible);
            return AlertDialog(
                title: Text(current.isEmpty
                    ? title
                    : 'Which current activities are ending?'),
                content: Form(
                    key: form,
                    child: SingleChildScrollView(
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                      if (showTime) ...[
                        LogTimeField(
                            label: 'Start',
                            key: ValueKey(shortcut),
                            value: at,
                            onChanged: (v) => update(() => at = v)),
                        StartShortcuts(
                            times,
                            (v) => update(() {
                                  shortcut++;
                                  at = v;
                                }))
                      ],
                      if (current.isNotEmpty) ...[
                        Wrap(children: [
                          TextButton(
                              onPressed: () =>
                                  update(() => ids.addAll(eligible)),
                              child: const Text('End all')),
                          TextButton(
                              onPressed: () => update(ids.clear),
                              child: const Text('Continue all'))
                        ]),
                        if (eligible.length != current.length)
                          const Text(
                              'Activities starting at or after this time will continue.'),
                        for (final item in current)
                          ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: EndMark(
                                  item.title,
                                  ids.contains(item.id),
                                  eligible.contains(item.id)
                                      ? () => update(() {
                                            if (!ids.add(item.id)) {
                                              ids.remove(item.id);
                                            }
                                          })
                                      : null),
                              title: Text(item.title),
                              enabled: eligible.contains(item.id),
                              onTap: () => update(() {
                                    if (!ids.add(item.id)) ids.remove(item.id);
                                  }))
                      ]
                    ]))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: at.isAfter(DateTime.now())
                          ? null
                          : () {
                              if (form.currentState!.validate()) {
                                Navigator.pop(context, (at: at, ids: ids));
                              }
                            },
                      child: Text(title == 'Start activity' ? 'Start' : title))
                ]);
          }));
}

Future<bool> confirmStart(BuildContext context, TrackingStore tracking,
    List<CurrentActivity> items) async {
  final current = await tracking.currentActivities();
  if (!context.mounted) return false;
  final decision = await chooseEndings(context, tracking, current,
      initial: items.first.startedAt, showTime: false);
  if (decision == null) return false;
  await tracking.startActivities(items, endIds: decision.ids);
  return true;
}
