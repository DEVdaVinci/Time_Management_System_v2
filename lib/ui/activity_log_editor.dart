import 'package:flutter/material.dart';

import '../domain/pilot_store.dart';
import 'log_time_field.dart';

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
  LogSubject? initial,
  String mode = 'active',
  String title = 'Log past activity',
}) =>
    showDialog<PilotLog>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ActivityLogEditor(
            choose: choose,
            start: start,
            end: end,
            existing: existing,
            initial: initial,
            mode: mode,
            title: title));

class _ActivityLogEditor extends StatefulWidget {
  const _ActivityLogEditor(
      {required this.choose,
      required this.start,
      required this.end,
      this.existing,
      this.initial,
      required this.mode,
      required this.title});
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
  late LogSubject? _subject;
  late final TextEditingController _title, _notes, _duration;
  late bool _approximateStart, _approximateEnd;
  String? _error;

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
    _title = TextEditingController(text: _subject?.title ?? '');
    _notes = TextEditingController(text: log?.notes ?? '');
    _duration = TextEditingController();
    _syncDuration();
  }

  void _syncDuration() {
    final seconds = _end.difference(_start).inSeconds;
    final minutes = seconds / 60;
    _duration.text = minutes == minutes.roundToDouble()
        ? minutes.toInt().toString()
        : minutes.toStringAsFixed(2);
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
    final amount = double.tryParse(text);
    if (amount == null ||
        !amount.isFinite ||
        amount <= 0 ||
        amount > 10000000) {
      return;
    }
    setState(() {
      _start = _end.subtract(Duration(seconds: (amount * 60).round()));
      if (_latestStart.isBefore(_start)) _latestStart = _start;
    });
  }

  void _save() {
    if (_form.currentState?.validate() != true) return;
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
            start: _start,
            end: _end,
            latestStart: latestStart,
            latestEnd: latestEnd,
            fixedDurationSeconds: fixed,
            context: existing?.context ?? widget.mode,
            sessionId: existing?.sessionId));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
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
                            label: Text(_subject?.provisional == false
                                ? _subject!.title
                                : 'Choose task, activity or action'),
                            onPressed: () async {
                              final selected =
                                  await widget.choose(context, false);
                              if (selected != null &&
                                  selected.isNotEmpty &&
                                  mounted) {
                                setState(() {
                                  _subject = selected.single;
                                  _title.text = _subject!.title;
                                });
                              }
                            }),
                        TextFormField(
                            controller: _title,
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
                                  onPressed: () =>
                                      setState(() => _subject = null),
                                  child: const Text('Remove link'))),
                        const SizedBox(height: 8),
                        LogTimeField(
                            label: 'Start',
                            value: _start,
                            onChanged: _setStart),
                        LogTimeField(
                            label: 'End', value: _end, onChanged: _setEnd),
                        TextFormField(
                            controller: _duration,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                                labelText: 'Duration (minutes)',
                                helperText:
                                    'Editing duration moves the start time'),
                            validator: (value) {
                              final n = double.tryParse(value ?? '');
                              return n != null &&
                                      n.isFinite &&
                                      n > 0 &&
                                      n <= 10000000
                                  ? null
                                  : 'Enter a positive duration';
                            },
                            onChanged: _durationChanged),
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
                        TextField(
                            controller: _notes,
                            decoration: const InputDecoration(
                                labelText: 'Notes (optional)'),
                            maxLines: 2),
                        if (_error != null)
                          Text(_error!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                      ])))),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
            FilledButton(onPressed: _save, child: const Text('Save'))
          ]);

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    _duration.dispose();
    super.dispose();
  }
}
