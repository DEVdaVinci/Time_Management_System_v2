import 'package:flutter/material.dart';
import '../data/template_store.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/templates.dart';
import '../domain/calendar_time.dart';
import '../data/organization_store.dart';
import 'object_selector.dart';

class TemplateHome extends StatefulWidget {
  const TemplateHome(
      {super.key,
      required this.store,
      required this.pilot,
      this.zoneId,
      this.organization});
  final TemplateStore store;
  final PilotStore pilot;
  final String? zoneId;
  final OrganizationStore? organization;
  @override
  State<TemplateHome> createState() => _TemplateHomeState();
}

class _TemplateHomeState extends State<TemplateHome> {
  List<RoutineTemplate> templates = [];
  List<RepeatRule> rules = [];
  List<PilotTask> tasks = [];
  List<PilotBlock> blocks = [];
  bool loading = true;
  OrganizationSnapshot? organization;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final a = await widget.store.templates();
      final b = await widget.store.rules();
      final c = await widget.pilot.tasks();
      final d = await widget.pilot.blocks();
      final taxonomy = await widget.organization?.snapshot();
      if (mounted) {
        setState(() {
          templates = a;
          rules = b;
          tasks = c;
          blocks = d;
          organization = taxonomy;
          loading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => loading = false);
        _message(error.toString());
      }
    }
  }

  void _message(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));
  String _title(String id) =>
      tasks
          .where((task) => task.id == id)
          .map((task) => task.title)
          .firstOrNull ??
      'Archived task';
  Future<bool> _run(Future<void> Function() action) async {
    try {
      await action();
      await _reload();
      return true;
    } catch (error) {
      if (mounted) _message(error.toString());
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Templates & recurring tasks')),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(20), children: [
                Text('Schedule templates',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                FilledButton.icon(
                    onPressed: () => _editTemplate(),
                    icon: const Icon(Icons.add),
                    label: const Text('New template')),
                if (templates.isEmpty)
                  const Padding(
                      padding: EdgeInsets.all(14),
                      child: Text(
                          'Create a routine, or a bank of work to select from.')),
                ...templates.map((template) => Card(
                        child: ListTile(
                      title: Text(template.title),
                      subtitle: Text(
                          '${template.slots.length} slots · ${template.capacityMinutes} min capacity'),
                      onTap: () => _apply(template),
                      trailing: IconButton(
                          tooltip: 'Edit template',
                          onPressed: () => _editTemplate(template),
                          icon: const Icon(Icons.edit_outlined)),
                    ))),
                const SizedBox(height: 28),
                Text('Recurring tasks',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                FilledButton.icon(
                    onPressed: () => _editRule(),
                    icon: const Icon(Icons.repeat),
                    label: const Text('New recurrence')),
                ...rules.map((rule) => Card(
                        child: ListTile(
                      title: Text(_title(rule.taskId)),
                      subtitle: Text(
                          '${rule.weekdays.length} days each week · ${rule.enabled ? 'Enabled' : 'Paused'}'),
                      onTap: () => _editRule(rule),
                      trailing: IconButton(
                          icon: const Icon(Icons.event_busy),
                          tooltip: 'Manage occurrences',
                          onPressed: () => _occurrences(rule)),
                    ))),
              ]),
      );

  Future<void> _editTemplate([RoutineTemplate? original]) async {
    final result = await Navigator.push<RoutineTemplate>(
        context,
        MaterialPageRoute(
            builder: (_) => _TemplateEditor(
                original: original, tasks: tasks, organization: organization)));
    if (result != null) await _run(() => widget.store.saveTemplate(result));
  }

  Future<void> _apply(RoutineTemplate template) async {
    final result = await Navigator.push<TemplatePreview>(
        context,
        MaterialPageRoute(
            builder: (_) => _ApplyTemplate(
                template: template,
                tasks: tasks,
                zoneId: widget.zoneId,
                organization: organization)));
    if (result != null) {
      final saved = await _run(() => widget.store.apply(result));
      if (mounted && saved) _message('Schedule template saved.');
    }
  }

  Future<void> _editRule([RepeatRule? original]) async {
    final result = await Navigator.push<RepeatRule>(
        context,
        MaterialPageRoute(
            builder: (_) => _RepeatEditor(
                original: original,
                tasks: tasks,
                zoneId: widget.zoneId,
                organization: organization)));
    if (result != null) {
      await _run(() async {
        await widget.store.saveRule(result);
        await widget.store.materializeRecurrences(
            DateTime.now(), addLocalDays(DateTime.now(), 90));
      });
    }
  }

  Future<void> _occurrences(RepeatRule rule) async {
    final items = blocks
        .where((block) => block.id.startsWith('recurrence:${rule.id}:'))
        .toList();
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Upcoming occurrences'),
              content: SizedBox(
                  width: 350,
                  child: ListView(shrinkWrap: true, children: [
                    const Text(
                        'Move an occurrence in Calendar. Skip keeps it from being regenerated.'),
                    for (final block in items
                        .where((block) => block.end.isAfter(DateTime.now())))
                      ListTile(
                          title: Text(dateKey(block.start)),
                          subtitle: Text(_title(block.taskId)),
                          trailing: TextButton(
                              onPressed: () async {
                                Navigator.pop(context);
                                await _run(() =>
                                    widget.store.skipOccurrence(block.id));
                              },
                              child: const Text('Skip'))),
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'))
              ],
            ));
  }
}

class _TemplateEditor extends StatefulWidget {
  const _TemplateEditor(
      {required this.original, required this.tasks, this.organization});
  final RoutineTemplate? original;
  final List<PilotTask> tasks;
  final OrganizationSnapshot? organization;
  @override
  State<_TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends State<_TemplateEditor> {
  late String title = widget.original?.title ?? '';
  late String capacity = (widget.original?.capacityMinutes ?? 120).toString();
  late int anchor = widget.original?.anchorMinute ?? 540;
  late bool ordered = widget.original?.ordered ?? true;
  late List<TemplateSlot> slots = [...?widget.original?.slots];

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Edit template')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          TextFormField(
              initialValue: title,
              decoration: const InputDecoration(labelText: 'Template name'),
              onChanged: (value) => title = value.trim()),
          TextFormField(
              initialValue: capacity,
              keyboardType: TextInputType.number,
              decoration:
                  const InputDecoration(labelText: 'Capacity in minutes'),
              onChanged: (value) => capacity = value),
          ListTile(
              title: const Text('Default anchor'),
              subtitle: Text(_clock(context, anchor)),
              trailing: const Icon(Icons.schedule),
              onTap: () async {
                final t = await _pickClock(context, anchor);
                if (t != null) setState(() => anchor = t);
              }),
          SwitchListTile(
              title: const Text('Preserve slot order'),
              subtitle: const Text(
                  'Turn off to reorder selected work when applying.'),
              value: ordered,
              onChanged: (value) => setState(() => ordered = value)),
          for (var index = 0; index < slots.length; index++)
            ListTile(
                title: Text(_slotTitle(slots[index], widget.tasks)),
                subtitle: Text(
                    '${slots[index].required ? 'Required' : 'Optional'} · ${slots[index].minutes} min'),
                onTap: () => _editSlot(index),
                trailing: Wrap(children: [
                  IconButton(
                      icon: const Icon(Icons.keyboard_arrow_up),
                      tooltip: 'Move up',
                      onPressed: index == 0
                          ? null
                          : () => setState(() =>
                              slots.insert(index - 1, slots.removeAt(index)))),
                  IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Remove slot',
                      onPressed: () => setState(() => slots.removeAt(index))),
                ])),
          OutlinedButton.icon(
              onPressed: () => _editSlot(null),
              icon: const Icon(Icons.add),
              label: const Text('Add slot')),
          FilledButton(
              onPressed: () {
                final cap = int.tryParse(capacity);
                if (title.isEmpty || cap == null || cap <= 0 || slots.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text(
                          'Enter a name, positive capacity and at least one slot.')));
                  return;
                }
                Navigator.pop(
                    context,
                    RoutineTemplate(
                        id: widget.original?.id ?? newId(),
                        title: title,
                        capacityMinutes: cap,
                        slots: slots,
                        anchorMinute: anchor,
                        ordered: ordered));
              },
              child: const Text('Save template')),
        ]),
      );
  Future<void> _editSlot(int? index) async {
    final old = index == null ? null : slots[index];
    var taskId = old?.taskId;
    var category = old?.category ?? '';
    var duration = (old?.minutes ?? 25).toString();
    var offset = (old?.relativeMinutes ?? 0).toString();
    var fixed = old?.fixedMinute;
    var required = old?.required ?? true;
    var specific = taskId != null;
    final value = await showDialog<TemplateSlot>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, local) => AlertDialog(
                  title: const Text('Template slot'),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    SwitchListTile(
                        title: const Text('Specific task'),
                        value: specific,
                        onChanged: (value) => local(() => specific = value)),
                    if (specific && widget.organization != null)
                      _TaskPicker(
                          label: 'Task',
                          tasks: widget.tasks
                              .where((t) => !t.archived || t.id == taskId)
                              .toList(),
                          organization: widget.organization!,
                          selected: taskId,
                          onChanged: (value) => local(() => taskId = value))
                    else if (specific)
                      DropdownButtonFormField<String>(
                          value: widget.tasks.any((task) => task.id == taskId)
                              ? taskId
                              : null,
                          decoration: const InputDecoration(labelText: 'Task'),
                          items: widget.tasks
                              .where((task) => !task.archived)
                              .map((task) => DropdownMenuItem(
                                  value: task.id, child: Text(task.title)))
                              .toList(),
                          onChanged: (v) => local(() => taskId = v)),
                    if (!specific && widget.organization != null)
                      ListTile(
                          title: const Text('Eligible category'),
                          subtitle: Text(
                              category.isEmpty ? 'Any category' : category),
                          trailing: const Icon(Icons.arrow_drop_down),
                          onTap: () async {
                            final org = widget.organization!;
                            final options = <String, String>{
                              for (final t in widget.tasks
                                  .where((t) => t.category.isNotEmpty))
                                t.category: t.category,
                              for (final c in org.categories)
                                c.title: org.categoryPath(c.id)
                            };
                            final choice = await showNamedOption(context,
                                title: 'Eligible category',
                                options: options.entries
                                    .map((e) => (e.key, e.value))
                                    .toList(),
                                selected: category,
                                clearLabel: 'Any category');
                            if (choice != null && context.mounted) {
                              local(() => category = choice);
                            }
                          })
                    else if (!specific)
                      TextFormField(
                          initialValue: category,
                          decoration: const InputDecoration(
                              labelText: 'Eligible category (blank = any)'),
                          onChanged: (v) => category = v.trim()),
                    SwitchListTile(
                        title: const Text('Required'),
                        value: required,
                        onChanged: (v) => local(() => required = v)),
                    TextFormField(
                        initialValue: duration,
                        decoration: const InputDecoration(
                            labelText: 'Duration in minutes'),
                        keyboardType: TextInputType.number,
                        onChanged: (v) => local(() => duration = v)),
                    SwitchListTile(
                        title: const Text('Fixed clock time'),
                        value: fixed != null,
                        onChanged: (v) => local(() => fixed = v ? 540 : null)),
                    if (fixed != null)
                      ListTile(
                          title: Text(_clock(context, fixed!)),
                          onTap: () async {
                            final t = await _pickClock(context, fixed!);
                            if (t != null) local(() => fixed = t);
                          }),
                    if (fixed == null)
                      TextFormField(
                          initialValue: offset,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                              labelText:
                                  'Minutes after previous slot / anchor'),
                          onChanged: (v) => local(() => offset = v)),
                  ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: (specific && taskId == null) ||
                                (int.tryParse(duration) ?? 0) <= 0 ||
                                (int.tryParse(offset) ?? -1) < 0
                            ? null
                            : () => Navigator.pop(
                                context,
                                TemplateSlot(
                                    id: old?.id ?? newId(),
                                    minutes: int.parse(duration),
                                    taskId: specific ? taskId : null,
                                    category: category,
                                    required: required,
                                    fixedMinute: fixed,
                                    relativeMinutes: int.parse(offset))),
                        child: const Text('Save'))
                  ],
                )));
    if (value != null && mounted) {
      setState(() => index == null ? slots.add(value) : slots[index] = value);
    }
  }
}

String _clock(BuildContext context, int minute) =>
    MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay(hour: minute ~/ 60, minute: minute % 60));
Future<int?> _pickClock(BuildContext context, int minute) async {
  final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60));
  return time == null ? null : time.hour * 60 + time.minute;
}

String _slotTitle(TemplateSlot slot, List<PilotTask> tasks) =>
    slot.taskId != null
        ? tasks
                .where((task) => task.id == slot.taskId)
                .map((task) => task.title)
                .firstOrNull ??
            'Unavailable task'
        : slot.category.isEmpty
            ? 'Any eligible task'
            : 'Category: ${slot.category}';

class _TaskPicker extends StatelessWidget {
  const _TaskPicker(
      {required this.label,
      required this.tasks,
      required this.organization,
      required this.selected,
      required this.onChanged,
      this.allowClear = false});
  final String label;
  final List<PilotTask> tasks;
  final OrganizationSnapshot organization;
  final String? selected;
  final ValueChanged<String?> onChanged;
  final bool allowClear;
  @override
  Widget build(BuildContext context) => ListTile(
      title: Text(label),
      subtitle: Text(tasks
              .where((t) => t.id == selected)
              .map((t) => t.title)
              .firstOrNull ??
          (allowClear ? 'Skip' : 'Choose task')),
      trailing: allowClear && selected != null
          ? IconButton(
              tooltip: 'Skip slot',
              onPressed: () => onChanged(null),
              icon: const Icon(Icons.clear))
          : const Icon(Icons.arrow_drop_down),
      onTap: () async {
        final result = await showObjectSelector(context,
            title: 'Select task',
            objects: [
              for (final task in tasks)
                SelectableObject(
                    ref: ObjectRef(OrganizationKind.task, task.id),
                    title: task.title,
                    subtitle: task.description)
            ],
            organization: organization,
            allowedKinds: {OrganizationKind.task},
            multiple: false,
            selected: {
              if (selected != null) ObjectRef(OrganizationKind.task, selected!)
            });
        if (result != null && context.mounted) onChanged(result.single.id);
      });
}

class _ApplyTemplate extends StatefulWidget {
  const _ApplyTemplate(
      {required this.template,
      required this.tasks,
      this.zoneId,
      this.organization});
  final RoutineTemplate template;
  final List<PilotTask> tasks;
  final String? zoneId;
  final OrganizationSnapshot? organization;
  @override
  State<_ApplyTemplate> createState() => _ApplyTemplateState();
}

class _ApplyTemplateState extends State<_ApplyTemplate> {
  DateTime date = DateTime.now();
  FoldChoice? fold;
  late int anchor = widget.template.anchorMinute;
  late List<TemplateSlot> slots = [...widget.template.slots];
  late final Map<String, String> selections = {
    for (final slot in slots)
      if (slot.required &&
          slot.taskId != null &&
          widget.tasks.any(slot.accepts))
        slot.id: slot.taskId!,
  };
  @override
  Widget build(BuildContext context) {
    TemplatePreview? preview;
    String? error;
    WallTimeException? wallIssue;
    try {
      preview = previewTemplate(widget.template, date, widget.tasks, selections,
          anchorMinute: anchor,
          order: slots.map((slot) => slot.id).toList(),
          zoneId: widget.zoneId,
          foldChoice: fold);
    } on WallTimeException catch (e) {
      wallIssue = e;
      error = e.toString();
    } catch (e) {
      error = e.toString();
    }
    final value = preview;
    return Scaffold(
        appBar: AppBar(title: Text(widget.template.title)),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          ListTile(
              title: const Text('Date'),
              subtitle: Text(dateKey(date)),
              onTap: () async {
                final chosen = await showDatePicker(
                    context: context,
                    initialDate: date,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100));
                if (chosen != null && mounted) {
                  setState(() {
                    date = chosen;
                    fold = null;
                  });
                }
              }),
          ListTile(
              title: const Text('Anchor time'),
              subtitle: Text(_clock(context, anchor)),
              onTap: () async {
                final chosen = await _pickClock(context, anchor);
                if (chosen != null && mounted) {
                  setState(() {
                    anchor = chosen;
                    fold = null;
                  });
                }
              }),
          if (widget.zoneId != null) Text('Time zone: ${widget.zoneId}'),
          for (var index = 0; index < slots.length; index++) ...[
            Row(children: [
              Expanded(
                  child: widget.organization != null
                      ? _TaskPicker(
                          label:
                              '${_slotTitle(slots[index], widget.tasks)} · ${slots[index].required ? 'Required' : 'Optional'}',
                          tasks:
                              widget.tasks.where(slots[index].accepts).toList(),
                          organization: widget.organization!,
                          selected: selections[slots[index].id],
                          allowClear: !slots[index].required,
                          onChanged: (value) => setState(() {
                                if (value == null) {
                                  selections.remove(slots[index].id);
                                } else {
                                  selections[slots[index].id] = value;
                                }
                              }))
                      : DropdownButtonFormField<String>(
                          value: selections[slots[index].id],
                          decoration: InputDecoration(
                              labelText:
                                  '${_slotTitle(slots[index], widget.tasks)} · ${slots[index].required ? 'Required' : 'Optional'}'),
                          items: [
                            if (!slots[index].required)
                              const DropdownMenuItem(
                                  value: '', child: Text('Skip')),
                            ...widget.tasks.where(slots[index].accepts).map(
                                (task) => DropdownMenuItem(
                                    value: task.id, child: Text(task.title))),
                          ],
                          onChanged: (value) => setState(() {
                                if (value == null || value.isEmpty) {
                                  selections.remove(slots[index].id);
                                } else {
                                  selections[slots[index].id] = value;
                                }
                              }))),
              if (!widget.template.ordered)
                IconButton(
                    tooltip: 'Move earlier',
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: index == 0
                        ? null
                        : () => setState(() =>
                            slots.insert(index - 1, slots.removeAt(index)))),
            ]),
          ],
          const SizedBox(height: 16),
          if (error != null)
            Text(error,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (wallIssue?.issue == WallTimeIssue.repeated)
            OutlinedButton(
                onPressed: () async {
                  final issue = wallIssue!;
                  final choice = await _showFold(context,
                      resolveWallTime(issue.zoneId, issue.date, issue.minute));
                  if (choice != null && mounted) setState(() => fold = choice);
                },
                child: const Text('Choose earlier or later clock time')),
          if (value != null) ...[
            Text(
                '${value.occupiedMinutes} / ${value.capacityMinutes} minutes occupied'),
            if (!value.fits)
              const Text(
                  'Over capacity. Change item selection or edit the template.'),
            for (final block in value.blocks)
              ListTile(
                  title: Text(widget.tasks
                      .firstWhere((task) => task.id == block.taskId)
                      .title),
                  subtitle: Text(
                      '${_clock(context, block.start.toLocal().hour * 60 + block.start.toLocal().minute)} – ${_clock(context, block.end.toLocal().hour * 60 + block.end.toLocal().minute)}')),
          ],
          FilledButton(
              onPressed: value == null || !value.fits || value.blocks.isEmpty
                  ? null
                  : () => Navigator.pop(context, value),
              child: const Text('Apply schedule')),
        ]));
  }
}

class _RepeatEditor extends StatefulWidget {
  const _RepeatEditor(
      {required this.original,
      required this.tasks,
      this.zoneId,
      this.organization});
  final RepeatRule? original;
  final List<PilotTask> tasks;
  final String? zoneId;
  final OrganizationSnapshot? organization;
  @override
  State<_RepeatEditor> createState() => _RepeatEditorState();
}

class _RepeatEditorState extends State<_RepeatEditor> {
  late String? taskId = widget.original?.taskId;
  late DateTime start = widget.original?.startDay ?? DateTime.now();
  late DateTime? end = widget.original?.endDay;
  late int minute = widget.original?.startMinute ?? 540;
  late String duration = (widget.original?.minutes ?? 30).toString();
  late Set<int> weekdays = {...?widget.original?.weekdays};
  late bool enabled = widget.original?.enabled ?? true;
  late final String? zone = widget.original?.zoneId ?? widget.zoneId;
  late FoldChoice? fold = widget.original?.foldChoice;
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Recurring task')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (widget.organization != null)
          _TaskPicker(
              label: 'Task',
              tasks: widget.tasks
                  .where((t) => !t.archived || t.id == taskId)
                  .toList(),
              organization: widget.organization!,
              selected: taskId,
              onChanged: (value) => setState(() => taskId = value))
        else
          DropdownButtonFormField<String>(
              value: taskId,
              decoration: const InputDecoration(labelText: 'Task'),
              items: widget.tasks
                  .where((task) => !task.archived || task.id == taskId)
                  .map((task) =>
                      DropdownMenuItem(value: task.id, child: Text(task.title)))
                  .toList(),
              onChanged: (value) => setState(() => taskId = value)),
        const SizedBox(height: 12),
        Wrap(spacing: 7, children: [
          for (var day = 1; day <= 7; day++)
            FilterChip(
                label: Text(
                    ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][day - 1]),
                selected: weekdays.contains(day),
                onSelected: (value) => setState(
                    () => value ? weekdays.add(day) : weekdays.remove(day))),
        ]),
        ListTile(
            title: const Text('Starts on'),
            subtitle: Text(dateKey(start)),
            onTap: () async {
              final date = await showDatePicker(
                  context: context,
                  initialDate: start,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100));
              if (date != null) setState(() => start = date);
            }),
        ListTile(
            title: const Text('Ends on (optional)'),
            subtitle: Text(end == null ? 'No end date' : dateKey(end!)),
            trailing: end == null
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear),
                    tooltip: 'Clear end date',
                    onPressed: () => setState(() => end = null)),
            onTap: () async {
              final date = await showDatePicker(
                  context: context,
                  initialDate: end ?? start,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100));
              if (date != null) setState(() => end = date);
            }),
        ListTile(
            title: const Text('Time'),
            subtitle: Text(_clock(context, minute)),
            onTap: () async {
              final time = await _pickClock(context, minute);
              if (time != null && mounted) {
                setState(() {
                  minute = time;
                  fold = null;
                });
              }
            }),
        if (zone != null)
          ListTile(
              title: Text('Time zone: $zone'),
              subtitle: Text(fold == null
                  ? 'Uses local clock time; repeated times require your choice.'
                  : 'Repeated time: ${fold!.name} occurrence')),
        TextFormField(
            initialValue: duration,
            decoration: const InputDecoration(labelText: 'Duration (minutes)'),
            keyboardType: TextInputType.number,
            onChanged: (v) => setState(() => duration = v)),
        SwitchListTile(
            title: const Text('Enabled'),
            value: enabled,
            onChanged: (v) => setState(() => enabled = v)),
        if (widget.original != null)
          const Text(
              'Existing occurrences stay independently editable. Updates affect newly generated occurrences.'),
        FilledButton(
            onPressed: taskId == null ||
                    weekdays.isEmpty ||
                    (int.tryParse(duration) ?? 0) <= 0 ||
                    (end != null && localDay(end!).isBefore(localDay(start)))
                ? null
                : _validateAndSave,
            child: const Text('Save recurrence')),
      ]));

  Future<void> _validateAndSave() async {
    final id = widget.original?.id ?? newId();
    RepeatRule make() => RepeatRule(
        id: id,
        taskId: taskId!,
        startDay: start,
        endDay: end,
        weekdays: weekdays,
        startMinute: minute,
        minutes: int.parse(duration),
        enabled: enabled,
        zoneId: zone,
        foldChoice: fold);
    final selectedZone = zone;
    if (selectedZone != null && enabled) {
      try {
        final today = dateInZone(selectedZone, DateTime.now());
        final startCivil = civilDay(start);
        final first = startCivil.isAfter(today) ? startCivil : today;
        final through = addCivilDays(first, 366);
        var check = make().expandWithIssues(first, through);
        final gap = check.issues
            .where((item) => item.issue == WallTimeIssue.gap)
            .firstOrNull;
        if (gap != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(gap.toString())));
          return;
        }
        final repeated = check.issues
            .where((item) => item.issue == WallTimeIssue.repeated)
            .firstOrNull;
        if (repeated != null) {
          final choice = await _showFold(context,
              resolveWallTime(repeated.zoneId, repeated.date, repeated.minute));
          if (choice == null || !mounted) return;
          setState(() => fold = choice);
          check = make().expandWithIssues(first, through);
          if (check.issues.isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(check.issues.first.toString())));
            return;
          }
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(error.toString())));
        }
        return;
      }
    }
    if (mounted) Navigator.pop(context, make());
  }
}

Future<FoldChoice?> _showFold(
        BuildContext context, WallTimeResolution resolved) =>
    showDialog<FoldChoice>(
        context: context,
        builder: (context) => SimpleDialog(
                title: const Text('This clock time occurs twice'),
                children: [
                  Text('${dateKey(resolved.date)} · ${resolved.zoneId}'),
                  for (var index = 0;
                      index < resolved.candidates.length;
                      index++)
                    SimpleDialogOption(
                        onPressed: () => Navigator.pop(context,
                            index == 0 ? FoldChoice.earlier : FoldChoice.later),
                        child: Text(
                            '${index == 0 ? 'Earlier' : 'Later'} · ${resolved.candidates[index].abbreviation} ${resolved.candidates[index].offsetLabel}')),
                ]));
