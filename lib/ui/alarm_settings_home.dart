import 'package:flutter/material.dart';
import '../data/alarm_settings_store.dart';
import '../domain/alarm_settings.dart';
import '../domain/calendar_time.dart';
import '../domain/pilot_store.dart' hide Row;

class AlarmSettingsHome extends StatefulWidget {
  const AlarmSettingsHome({super.key, required this.store, this.zoneId});
  final AlarmSettingsStore store;
  final String? zoneId;
  @override
  State<AlarmSettingsHome> createState() => _AlarmSettingsHomeState();
}

class _AlarmSettingsHomeState extends State<AlarmSettingsHome> {
  List<AlarmRule> rules = [];
  List<CheckInQuestion> questions = [];
  bool loading = true;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final a = await widget.store.rules();
      final b = await widget.store.questions();
      if (mounted) {
        setState(() {
          rules = a;
          questions = b;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => loading = false);
        _message(e.toString());
      }
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> _write(Future<void> Function() operation) async {
    try {
      await operation();
      await _reload();
    } catch (e) {
      if (mounted) _message(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Alarms & check-ins')),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(20), children: [
                Text('Alarm presets',
                    style: Theme.of(context).textTheme.titleLarge),
                const Text(
                    'Enabled presets apply automatically. Android may delay some background cues.'),
                FilledButton.icon(
                    onPressed: () => _editRule(),
                    icon: const Icon(Icons.add_alarm),
                    label: const Text('Add alarm')),
                OutlinedButton(
                    onPressed: _quarterPreset,
                    child: const Text('Add quarter-break cues')),
                ...rules.map((rule) => Card(
                        child: ListTile(
                      title: Text(rule.title),
                      subtitle: Text('${_describeRule(rule)} · ${rule.sound}'
                          '${rule.opensCheckIn ? ' · Check-in' : ''}'),
                      onTap: () => _editRule(rule),
                      trailing: Semantics(
                          label: 'Enable ${rule.title}',
                          child: Switch(
                              value: rule.enabled,
                              onChanged: (enabled) => _write(() => widget.store
                                  .saveRule(rule.withEnabled(enabled))))),
                    ))),
                const SizedBox(height: 24),
                Text('Check-in questions',
                    style: Theme.of(context).textTheme.titleLarge),
                const Text(
                    'Use the arrows to change the order of questions. The deviation question appears when an observed activity conflicts with the schedule.'),
                for (var index = 0; index < questions.length; index++)
                  ListTile(
                    title: Text(questions[index].prompt),
                    subtitle: Text(
                        '${questions[index].type.name} · ${questions[index].required ? 'Required' : 'Optional'}'),
                    onTap: () => _editQuestion(index),
                    leading: Checkbox(
                        value: questions[index].enabled,
                        onChanged: (value) {
                          final old = questions[index];
                          final next = [...questions];
                          next[index] = CheckInQuestion(
                              id: old.id,
                              prompt: old.prompt,
                              type: old.type,
                              role: old.role,
                              required: old.required,
                              enabled: value ?? false);
                          _write(() => widget.store.saveQuestions(next));
                        }),
                    trailing: IconButton(
                        tooltip: 'Move question up',
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: index == 0
                            ? null
                            : () {
                                final next = [...questions];
                                next.insert(index - 1, next.removeAt(index));
                                _write(() => widget.store.saveQuestions(next));
                              }),
                  ),
                OutlinedButton.icon(
                    onPressed: () => _editQuestion(null),
                    icon: const Icon(Icons.add),
                    label: const Text('Add question')),
                TextButton(
                    onPressed: () => _write(() =>
                        widget.store.saveQuestions([...defaultQuestions])),
                    child: const Text('Restore default questions')),
              ]),
      );
  String _describeRule(AlarmRule rule) {
    switch (rule.kind) {
      case AlarmKind.clock:
        return 'At ${MaterialLocalizations.of(context).formatMediumDate(rule.anchor)} ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(rule.anchor))}';
      case AlarmKind.interval:
        return 'Every ${rule.delaySeconds ~/ 60}m ${rule.delaySeconds % 60}s';
      case AlarmKind.eventOffset:
        return '${rule.delaySeconds ~/ 60}m ${rule.delaySeconds % 60}s after ${rule.eventMode} begins';
      case AlarmKind.fraction:
        return '${rule.fractionPercent}% of ${rule.eventMode} time';
    }
  }

  Future<void> _quarterPreset() async {
    await _write(() async {
      for (final percentage in [25, 50, 75, 100]) {
        await widget.store.saveRule(AlarmRule(
            id: 'break-quarter-$percentage',
            title: '$percentage% of break',
            kind: AlarmKind.fraction,
            anchor: DateTime.now(),
            fractionPercent: percentage,
            message: percentage == 100
                ? 'Break ended. Ready to resume?'
                : 'Break $percentage% complete.'));
      }
    });
  }

  Future<void> _editRule([AlarmRule? rule]) async {
    final item = await Navigator.push<AlarmRule>(
        context,
        MaterialPageRoute(
            builder: (_) =>
                _AlarmEditor(original: rule, zoneId: widget.zoneId)));
    if (item != null) await _write(() => widget.store.saveRule(item));
  }

  Future<void> _editQuestion(int? index) async {
    final old = index == null ? null : questions[index];
    var prompt = old?.prompt ?? '';
    var type = old?.type ?? QuestionType.text;
    var required = old?.required ?? false;
    final item = await showDialog<CheckInQuestion>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, setLocal) => AlertDialog(
                  title: const Text('Check-in question'),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextFormField(
                        initialValue: prompt,
                        decoration:
                            const InputDecoration(labelText: 'Question'),
                        onChanged: (value) =>
                            setLocal(() => prompt = value.trim())),
                    DropdownButtonFormField<QuestionType>(
                        value: type,
                        decoration:
                            const InputDecoration(labelText: 'Answer type'),
                        items: QuestionType.values
                            .map((value) => DropdownMenuItem(
                                value: value, child: Text(value.name)))
                            .toList(),
                        onChanged:
                            old != null && old.role != QuestionRole.custom
                                ? null
                                : (value) => setLocal(() => type = value!)),
                    SwitchListTile(
                        title: const Text('Required'),
                        value: required,
                        onChanged: (value) => setLocal(() => required = value)),
                  ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: prompt.isEmpty
                            ? null
                            : () => Navigator.pop(
                                context,
                                CheckInQuestion(
                                    id: old?.id ?? newId(),
                                    prompt: prompt,
                                    type: type,
                                    role: old?.role ?? QuestionRole.custom,
                                    required: required,
                                    enabled: old?.enabled ?? true)),
                        child: const Text('Save'))
                  ],
                )));
    if (item != null) {
      final next = [...questions];
      if (index == null) {
        next.add(item);
      } else {
        next[index] = item;
      }
      await _write(() => widget.store.saveQuestions(next));
    }
  }
}

class _AlarmEditor extends StatefulWidget {
  const _AlarmEditor({required this.original, this.zoneId});
  final AlarmRule? original;
  final String? zoneId;
  @override
  State<_AlarmEditor> createState() => _AlarmEditorState();
}

class _AlarmEditorState extends State<_AlarmEditor> {
  late String title = widget.original?.title ?? '';
  late String message = widget.original?.message ?? '';
  late AlarmKind kind = widget.original?.kind ?? AlarmKind.clock;
  late DateTime anchor =
      widget.original?.anchor ?? DateTime.now().add(const Duration(minutes: 5));
  late String seconds = (widget.original?.delaySeconds ?? 300).toString();
  late String fraction = (widget.original?.fractionPercent ?? 50).toString();
  late String eventMode = widget.original?.eventMode ?? 'break';
  late String sound = widget.original?.sound ?? 'default';
  late bool spoken = widget.original?.spoken ?? false;
  late bool opensCheckIn = widget.original?.opensCheckIn ?? false;
  late bool enabled = widget.original?.enabled ?? true;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Edit alarm')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          TextFormField(
              initialValue: title,
              decoration: const InputDecoration(labelText: 'Alarm name'),
              onChanged: (v) => setState(() => title = v.trim())),
          TextFormField(
              initialValue: message,
              decoration:
                  const InputDecoration(labelText: 'Message (optional)'),
              onChanged: (v) => message = v.trim()),
          DropdownButtonFormField<AlarmKind>(
              value: kind,
              decoration: const InputDecoration(labelText: 'Timing'),
              items: const [
                DropdownMenuItem(
                    value: AlarmKind.clock, child: Text('Specific time')),
                DropdownMenuItem(
                    value: AlarmKind.interval,
                    child: Text('Repeating interval')),
                DropdownMenuItem(
                    value: AlarmKind.eventOffset,
                    child: Text('Time after an event')),
                DropdownMenuItem(
                    value: AlarmKind.fraction,
                    child: Text('Percentage of event duration')),
              ],
              onChanged: (v) => setState(() => kind = v!)),
          if (kind == AlarmKind.clock || kind == AlarmKind.interval)
            ListTile(
                title: Text(kind == AlarmKind.clock
                    ? 'Date and time'
                    : 'First occurrence'),
                subtitle: Text(anchor.toLocal().toString().substring(0, 16)),
                onTap: _pickAnchor),
          if (kind == AlarmKind.interval || kind == AlarmKind.eventOffset)
            TextFormField(
                initialValue: seconds,
                decoration: const InputDecoration(
                    labelText: 'Seconds until cue / repeat interval'),
                keyboardType: TextInputType.number,
                onChanged: (v) => setState(() => seconds = v)),
          if (kind == AlarmKind.fraction)
            TextFormField(
                initialValue: fraction,
                decoration:
                    const InputDecoration(labelText: 'Percentage (1–100)'),
                keyboardType: TextInputType.number,
                onChanged: (v) => setState(() => fraction = v)),
          if (kind == AlarmKind.fraction || kind == AlarmKind.eventOffset)
            DropdownButtonFormField<String>(
                value: eventMode,
                decoration: const InputDecoration(labelText: 'Event'),
                items: const [
                  DropdownMenuItem(value: 'break', child: Text('Start break')),
                  DropdownMenuItem(value: 'active', child: Text('Start work'))
                ],
                onChanged: (v) => setState(() => eventMode = v!)),
          DropdownButtonFormField<String>(
              value: sound,
              decoration: const InputDecoration(labelText: 'Sound'),
              items: const [
                DropdownMenuItem(
                    value: 'default', child: Text('Default notification')),
                DropdownMenuItem(
                    value: 'alarm', child: Text('System alarm tone')),
                DropdownMenuItem(value: 'silent', child: Text('Silent'))
              ],
              onChanged: (v) => setState(() => sound = v!)),
          SwitchListTile(
              title: const Text('Speak message'),
              value: spoken,
              onChanged: (v) => setState(() => spoken = v)),
          SwitchListTile(
              title: const Text('Check-in reminder'),
              subtitle: const Text(
                  'Open your check-in when you tap the notification.'),
              value: opensCheckIn,
              onChanged: (v) => setState(() => opensCheckIn = v)),
          SwitchListTile(
              title: const Text('Enabled'),
              value: enabled,
              onChanged: (v) => setState(() => enabled = v)),
          FilledButton(
              onPressed: title.isEmpty ? null : _save,
              child: const Text('Save alarm')),
        ]),
      );
  Future<void> _pickAnchor() async {
    final current = anchor.toLocal();
    final date = await showDatePicker(
        context: context,
        initialDate: current,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100));
    if (date == null || !mounted) return;
    final value = await showTimePicker(
        context: context, initialTime: TimeOfDay.fromDateTime(current));
    if (value == null || !mounted) return;
    final zone = widget.zoneId;
    if (zone == null) {
      setState(() => anchor =
          DateTime(date.year, date.month, date.day, value.hour, value.minute));
      return;
    }
    final resolved =
        resolveWallTime(zone, date, value.hour * 60 + value.minute);
    if (resolved.isGap) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              WallTimeException(WallTimeIssue.gap, zone, date, resolved.minute)
                  .toString())));
      return;
    }
    if (resolved.isRepeated) {
      final fold = await showDialog<FoldChoice>(
          context: context,
          builder: (context) => SimpleDialog(
                  title: const Text('This clock time occurs twice'),
                  children: [
                    SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, FoldChoice.earlier),
                        child: Text(
                            'Earlier (${resolved.candidates.first.offsetLabel})')),
                    SimpleDialogOption(
                        onPressed: () =>
                            Navigator.pop(context, FoldChoice.later),
                        child: Text(
                            'Later (${resolved.candidates.last.offsetLabel})')),
                  ]));
      if (fold == null || !mounted) return;
      setState(() => anchor = resolved.choose(fold: fold));
    } else {
      setState(() => anchor = resolved.choose());
    }
  }

  void _save() {
    final rule = AlarmRule(
        id: widget.original?.id ?? newId(),
        title: title,
        kind: kind,
        anchor: anchor,
        message: message,
        sound: sound,
        spoken: spoken,
        opensCheckIn: opensCheckIn,
        enabled: enabled,
        delaySeconds: int.tryParse(seconds) ?? 0,
        fractionPercent: int.tryParse(fraction) ?? 0,
        eventMode: eventMode);
    try {
      rule.validate();
      Navigator.pop(context, rule);
    } catch (error) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }
}

class ConfigurableCheckInHome extends StatefulWidget {
  const ConfigurableCheckInHome(
      {super.key, required this.store, required this.pilot, this.hasDeviation});
  final AlarmSettingsStore store;
  final PilotStore pilot;
  final Future<bool> Function()? hasDeviation;
  @override
  State<ConfigurableCheckInHome> createState() =>
      _ConfigurableCheckInHomeState();
}

class _ConfigurableCheckInHomeState extends State<ConfigurableCheckInHome> {
  ConfigurableCheckIn? draft;
  String? error;
  bool saving = false;
  Future<void> _tail = Future.value();
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      var value = await widget.store.pending();
      if (value == null) {
        final all = await widget.pilot.checkIns();
        final submitted = all.where((item) => item.submitted).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        final since = submitted.isEmpty
            ? DateTime.now().subtract(const Duration(hours: 1))
            : submitted.first.createdAt;
        final deviated = widget.hasDeviation != null
            ? await widget.hasDeviation!()
            : detectedDeviation(
                await widget.pilot.logs(), await widget.pilot.blocks(), since);
        final enabled = (await widget.store.questions())
            .where((q) =>
                q.enabled && (q.role != QuestionRole.deviation || deviated))
            .toList();
        value = ConfigurableCheckIn(
            id: newId(),
            startedAt: DateTime.now(),
            answers: {},
            questions: enabled);
        await widget.store.saveDraft(value);
      }
      if (mounted) setState(() => draft = value);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  void _answer(String id, String value) {
    final old = draft!;
    final next = ConfigurableCheckIn(
        id: old.id,
        startedAt: old.startedAt,
        answers: {...old.answers, id: value},
        questions: old.questions);
    setState(() => draft = next);
    _tail =
        _tail.then((_) => widget.store.saveDraft(next)).catchError((Object e) {
      if (mounted) setState(() => error = e.toString());
    });
  }

  Future<void> _submit() async {
    setState(() => saving = true);
    try {
      await _tail;
      await widget.store.submit(draft!);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          saving = false;
        });
      }
    }
  }

  String? _dropdownValue(CheckInQuestion question, String? answer) {
    if (answer == null || answer.trim().isEmpty) return null;
    if (question.type == QuestionType.yesNo) {
      final normalized = answer.trim().toLowerCase();
      if (normalized == 'yes') return 'Yes';
      if (normalized == 'no') return 'No';
      return null;
    }
    final scale = int.tryParse(answer);
    return scale == null || scale < 0 || scale > 10 ? null : scale.toString();
  }

  @override
  Widget build(BuildContext context) {
    final item = draft;
    return Scaffold(
        appBar: AppBar(title: const Text('Check in'), actions: [
          if (item != null)
            IconButton(
                tooltip: 'Discard draft',
                icon: const Icon(Icons.delete_outline),
                onPressed: saving
                    ? null
                    : () async {
                        final answer = await showDialog<bool>(
                            context: context,
                            builder: (context) => AlertDialog(
                                    title: const Text('Discard check-in?'),
                                    content: const Text(
                                        'Your unanswered and saved draft responses will be discarded.'),
                                    actions: [
                                      TextButton(
                                          onPressed: () =>
                                              Navigator.pop(context, false),
                                          child: const Text('Keep draft')),
                                      FilledButton(
                                          onPressed: () =>
                                              Navigator.pop(context, true),
                                          child: const Text('Discard'))
                                    ]));
                        if (answer == true) {
                          await _tail;
                          await widget.store.discardDraft(item.id);
                          if (context.mounted) Navigator.pop(context);
                        }
                      }),
        ]),
        body: item == null
            ? Center(
                child: error == null
                    ? const CircularProgressIndicator()
                    : Text(error!))
            : ListView(padding: const EdgeInsets.all(20), children: [
                const Text('Your answers are saved as a draft while you work.'),
                const SizedBox(height: 12),
                for (final question in item.questions)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: question.type == QuestionType.text
                          ? TextFormField(
                              key: ValueKey(question.id),
                              initialValue: item.answers[question.id] ?? '',
                              decoration: InputDecoration(
                                  labelText: question.prompt,
                                  helperText: question.required
                                      ? 'Required'
                                      : 'Optional'),
                              minLines: 1,
                              maxLines: 4,
                              onChanged: (value) => _answer(question.id, value))
                          : DropdownButtonFormField<String>(
                              key: ValueKey(question.id),
                              value: _dropdownValue(
                                  question, item.answers[question.id]),
                              decoration: InputDecoration(
                                  labelText: question.prompt,
                                  helperText: question.required
                                      ? 'Required'
                                      : 'Optional'),
                              items: (question.type == QuestionType.scale
                                      ? [
                                          for (var index = 0;
                                              index <= 10;
                                              index++)
                                            index.toString()
                                        ]
                                      : ['Yes', 'No'])
                                  .map((value) => DropdownMenuItem(
                                      value: value, child: Text(value)))
                                  .toList(),
                              onChanged: (value) {
                                if (value != null) _answer(question.id, value);
                              },
                            )),
                if (error != null)
                  Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                FilledButton(
                    onPressed: !item.complete || saving ? null : _submit,
                    child: Text(saving ? 'Saving…' : 'Finish check-in')),
              ]));
  }
}
