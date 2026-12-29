import 'package:flutter/material.dart';
import '../data/sqlite_pilot_store.dart';
import '../domain/day_plan.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/planning.dart';
import '../domain/organization.dart';
import '../domain/templates.dart';
import 'shared_object.dart';
import 'activity_log_editor.dart';
import '../domain/tracking.dart';
import 'object_selector.dart';

class PlanChoices {
  PlanChoices(this.objects, this.labels, this.pools);
  final Map<String, SharedObject> objects;
  final Map<String, String> labels;
  final Map<String, Set<String>> pools;
  static Future<PlanChoices> load(SQLitePilotStore store,
      {List<PilotTask>? tasks, WorkIndex? workIndex}) async {
    tasks ??= await store.tasks();
    final defs = await store.planning.definitions();
    final objects = await sharedObjects(store,
        tasks: tasks, workIndex: workIndex, definitions: defs);
    final goals = GoalGraph(await store.planning.goals(), tasks);
    final graph = WorkGraph(defs);
    final org = await store.organization.snapshot();
    final labels = <String, String>{};
    final pools = <String, Set<String>>{};
    for (final o in objects.values.where((o) => !o.archived)) {
      labels['object:${o.id}'] = o.title;
    }
    for (final t in tasks.where((t) => !t.archived && t.category.isNotEmpty)) {
      labels['category:${t.category}'] = 'Category · ${t.category}';
      (pools['category:${t.category}'] ??= {}).add(t.id);
    }
    for (final category in org.categories) {
      final key = 'category:${org.categoryPath(category.id)}';
      labels[key] = 'Category · ${key.substring(9)}';
      for (final o in objects.values.where((o) => !o.archived)) {
        if (org.categoryMatches(
            ObjectRef(
                o.kind == 'task'
                    ? OrganizationKind.task
                    : o.kind == 'action'
                        ? OrganizationKind.action
                        : OrganizationKind.activity,
                o.id),
            category.id)) (pools[key] ??= {}).add(o.id);
      }
    }
    for (final d in defs.where((d) => !d.archived && d.components.isNotEmpty)) {
      labels['activity:${d.id}'] = 'Steps of ${d.title}';
      pools['activity:${d.id}'] = graph.leafIds(d.id);
    }
    labels['category:*'] = 'Any task';
    pools['category:*'] = {
      for (final t in tasks)
        if (!t.archived && !t.effectiveCompleted) t.id
    };
    for (final list in await store.planning.focusLists()) {
      final key = 'focus:${list.id}';
      labels[key] = 'Focus List · ${list.title}';
      pools[key] = {
        for (final key
            in resolveFocus(list.start, [list], goals, graph).included)
          key.split(':').last
      };
    }
    return PlanChoices(objects, labels, pools);
  }

  bool usable(PlanItem item) {
    final object = objects[item.selected];
    return object != null &&
        !object.archived &&
        (item.ref.startsWith('object:') ||
            !item.pending ||
            pools[item.ref]?.contains(object.id) == true);
  }

  String name(PlanItem i) =>
      objects[i.selected]?.title ?? labels[i.ref] ?? 'Unavailable item';
  Iterable<SharedObject> eligible(PlanItem i) => [
        for (final id in pools[i.ref] ?? const <String>{})
          if (objects[id] != null && !objects[id]!.archived) objects[id]!
      ];
}

class DayBuilder extends StatefulWidget {
  const DayBuilder(this.store, this.date, this.choices,
      {super.key, this.source, this.copy = false, this.template = false});
  final SQLitePilotStore store;
  final DateTime date;
  final PlanChoices choices;
  final DayPlan? source;
  final bool template, copy;
  @override
  State<DayBuilder> createState() => _DayBuilderState();
}

class _DayBuilderState extends State<DayBuilder> {
  late final plan = DayPlan(
      widget.source?.id ?? 'day:${dateKey(widget.date)}',
      dateKey(widget.date),
      widget.date,
      widget.source == null
          ? []
          : DayPlan.fromRow(widget.source!.toRow()).blocks);
  late final blocks = plan.blocks;
  late var options = widget.choices;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    if (widget.copy || widget.template) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) load(template: widget.template);
      });
    }
  }

  String clock(DateTime d) {
    final local = d.toLocal();
    final time = TimeOfDay.fromDateTime(local).format(context);
    return DateUtils.isSameDay(local, widget.date)
        ? time
        : '${date(local)} $time';
  }

  String date(DateTime d) =>
      MaterialLocalizations.of(context).formatMediumDate(d);
  Future<void> load({bool template = false}) async {
    if (saving) return;
    setState(() => saving = true);
    try {
      await _loadOptions(template: template);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not load the plan. $error')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _loadOptions({required bool template}) async {
    final plans = await widget.store.dayPlans();
    final choices = <String, DayPlan>{
      for (final p in plans)
        if ((p.date == null) == template &&
            p.blocks.isNotEmpty &&
            p.id != plan.id)
          p.id: DayPlan(p.id, p.title, p.date, [...p.blocks])
    };
    if (template) {
      for (final routine in await widget.store.templates.templates()) {
        final id = 'routine:${routine.id}';
        final routineBlocks = <DayBlock>[];
        // Preserve fixed anchors and offsets when importing a timed routine.
        final anchored = routine.slots
            .any((s) => s.fixedMinute != null || s.relativeMinutes != 0);
        final ordered = PlanGroup(ordered: routine.ordered);
        for (final slot in routine.slots) {
          final ref = slot.taskId == null
              ? 'category:${slot.category.isEmpty ? '*' : slot.category}'
              : 'object:${slot.taskId}';
          final item =
              PlanItem(ref, required: slot.required, minutes: slot.minutes);
          if (!anchored) {
            ordered.items.add(item);
            continue;
          }
          final previous = routineBlocks.lastOrNull;
          final fixed = slot.fixedMinute;
          routineBlocks.add(DayBlock(
              id: newId(),
              name: options.name(item),
              minute:
                  fixed ?? (routine.anchorMinute + slot.relativeMinutes) % 1440,
              after: fixed == null ? previous?.id : null,
              offset:
                  fixed == null && previous != null ? slot.relativeMinutes : 0,
              minutes: slot.minutes,
              groups: [
                PlanGroup(items: [item])
              ]));
        }
        if (ordered.items.isNotEmpty) {
          routineBlocks.add(DayBlock(
              id: newId(),
              name: routine.title,
              minute: routine.anchorMinute,
              minutes: routine.capacityMinutes,
              groups: [ordered]));
        }
        if (routineBlocks.isNotEmpty) {
          choices[id] = DayPlan(id, routine.title, null, routineBlocks);
        }
      }
    } else {
      final calendar = await widget.store.blocks();
      for (final e in calendar.where((e) => !e.id.startsWith('plan:'))) {
        final start = e.start.toLocal();
        final id = 'day:${dateKey(start)}';
        if (id == plan.id) continue;
        choices.putIfAbsent(id, () => DayPlan(id, dateKey(start), start, []));
        final minutes = e.end.difference(e.start).inMinutes.clamp(1, 1440);
        choices[id]!.blocks.add(DayBlock(
                id: newId(),
                name: options.objects[e.taskId]?.title ?? e.contextLabel,
                type: e.contextLabel,
                minute: start.hour * 60 + start.minute,
                minutes: minutes,
                window: e.latestStart
                        ?.difference(e.start)
                        .inMinutes
                        .clamp(0, 1440 - minutes) ??
                    0,
                groups: [
                  PlanGroup(items: [
                    PlanItem('object:${e.taskId}', minutes: minutes),
                    for (final id in e.allowedTaskIds)
                      PlanItem('object:$id', required: false),
                    for (final c in e.allowedCategories)
                      PlanItem('category:$c', required: false)
                  ])
                ]));
      }
    }
    if (!mounted) return;
    if (choices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(template
              ? 'Save a block or day as a template first.'
              : 'Create a day to copy first.')));
      return;
    }
    final id = await showNamedOption(context,
        title: template ? 'Apply template' : 'Copy day',
        options: [for (final p in choices.values) (p.id, p.title)]);
    if (id == null || !mounted) return;
    final copied = choices[id]!.copyBlocks();
    DayPlan(plan.id, plan.title, plan.date, [...blocks, ...copied]).schedule();
    setState(() => blocks.addAll(copied));
  }

  void detach(DayBlock copy, PilotBlock entry) {
    copy.minute = entry.start.hour * 60 + entry.start.minute;
    copy.window = entry.latestStart?.difference(entry.start).inMinutes ?? 0;
    copy.after = null;
    copy.offset = 0;
  }

  Future<void> saveTemplate(List<DayBlock> selected) async {
    if (saving) return;
    var title = selected.length == 1 ? selected.single.name : '';
    final name = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('Save template'),
                content: TextFormField(
                    initialValue: title,
                    autofocus: true,
                    decoration:
                        const InputDecoration(labelText: 'Template name'),
                    onChanged: (v) => title = v.trim()),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        if (title.isEmpty) {
                          ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
                              content: Text('Enter a template name.')));
                          return;
                        }
                        Navigator.pop(ctx, title);
                      },
                      child: const Text('Save'))
                ]));
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => saving = true);
    try {
      final source = DayPlan(newId(), name, null, selected);
      final copies = source.copyBlocks();
      if (selected.length == 1 && selected.single.after != null) {
        detach(copies.first, plan.schedule()[blocks.indexOf(selected.first)]);
      }
      await widget.store
          .saveDay(DayPlan(source.id, name, null, copies), createOnly: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            behavior: SnackBarBehavior.floating,
            margin: EdgeInsets.fromLTRB(12, 8, 12, 76),
            content: Text('Template saved')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not save the template. $error')));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> edit([DayBlock? original]) async {
    final start = blocks.isEmpty ? null : plan.schedule().last.end;
    final b = original == null
        ? DayBlock(
            id: newId(),
            name: '',
            minute: blocks.isEmpty ? 540 : start!.hour * 60 + start.minute)
        : DayBlock.fromRow(original.toRow());
    final result = await Navigator.push<DayBlock>(
        context,
        MaterialPageRoute(
            builder: (_) => BlockEditor(
                b,
                blocks.takeWhile((e) => e != original).toList(),
                options,
                widget.store)));
    if (result == null || !mounted) return;
    final updated = await PlanChoices.load(widget.store);
    final candidate = [...blocks];
    if (original == null) {
      candidate.add(result);
    } else {
      candidate[blocks.indexOf(original)] = result;
    }
    try {
      DayPlan(plan.id, plan.title, plan.date, candidate).schedule();
    } on FormatException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      options = updated;
      if (original == null) {
        blocks.add(result);
      } else {
        blocks[blocks.indexOf(original)] = result;
      }
    });
  }

  Future<void> preview() async {
    if (saving) return;
    setState(() => saving = true);
    try {
      final entries = plan.schedule();
      final others = (await widget.store.blocks())
          .where((e) => !e.id.startsWith('plan:${plan.id}:'))
          .toList();
      if (!mounted) return;
      final byId = {for (final b in blocks) b.id: b};
      final lines = <String>[];
      final warnings = <String>[];
      for (final pair in entries.indexed) {
        final e = pair.$2, b = blocks[pair.$1];
        lines.add(
            '${clock(e.start)} – ${clock(e.latestEnd ?? e.end)}  ${b.name} · ${b.minutes} min');
        for (final group in b.groups) {
          final names = group.items
              .map(
                  (i) => '${options.name(i)}${i.required ? '' : ' (optional)'}')
              .join(group.ordered ? ' then ' : ', ');
          lines.add('${group.ordered ? 'In order' : 'Any order'}: $names');
        }
        if (b.items.isEmpty) {
          warnings.add('${b.name} has no items.');
        }
        for (final i in b.items) {
          if (i.selected != null && !options.usable(i)) {
            warnings.add(
                '${options.name(i)} is unavailable. Edit ${b.name} before starting.');
          } else if (i.selected == null && options.eligible(i).isEmpty) {
            warnings.add('${options.name(i)} has no eligible items.');
          }
        }
        final total = b.items.fold<int>(0, (v, i) => v + i.minutes);
        final required = b.items
            .where((i) => i.required)
            .fold<int>(0, (v, i) => v + i.minutes);
        if (total > b.minutes) {
          warnings.add(required > b.minutes
              ? '${b.name} exceeds capacity by ${required - b.minutes} min for required items.'
              : '${b.name} exceeds capacity by ${total - b.minutes} min if you include every optional item.');
        }
        // A relative block follows every ancestor, even if their
        // flexible time windows overlap.
        final anchors = <String>{};
        var anchor = b.after;
        while (anchor != null) {
          anchors.add('plan:${plan.id}:$anchor');
          anchor = byId[anchor]?.after;
        }
        for (final other in [...others, ...entries.take(pair.$1)]) {
          if (anchors.contains(other.id)) continue;
          if (e.start.isBefore(other.latestEnd ?? other.end) &&
              other.start.isBefore(e.latestEnd ?? e.end)) {
            final title = blocks
                    .where((x) => 'plan:${x.id}' == other.taskId)
                    .firstOrNull
                    ?.name ??
                options.objects[other.taskId]?.title ??
                other.contextLabel;
            final from = e.start.isAfter(other.start) ? e.start : other.start;
            final to =
                (e.latestEnd ?? e.end).isBefore(other.latestEnd ?? other.end)
                    ? (e.latestEnd ?? e.end)
                    : (other.latestEnd ?? other.end);
            warnings.add(
                '${b.name} overlaps $title at ${clock(from)} to ${clock(to)}.');
          }
        }
      }
      final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: Text('Preview · ${date(widget.date)}'),
                  content: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        for (final line in lines)
                          ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(line)),
                        for (final warning in warnings)
                          ListTile(
                              leading: const Icon(Icons.warning_amber),
                              title: Text(warning)),
                        if (others.any(
                            (e) => DateUtils.isSameDay(e.start, widget.date)))
                          const Text(
                              'Existing calendar appointments will stay in place.')
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Adjust')),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(warnings.isEmpty
                            ? 'Apply day'
                            : 'Apply with conflicts'))
                  ]));
      if (ok == true) {
        if (!mounted) return;
        await widget.store.saveDay(plan,
            expected: widget.source, createOnly: widget.source == null);
        if (mounted) Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = plan.schedule();
    return Scaffold(
        appBar: AppBar(title: Text('Build day · ${date(widget.date)}')),
        body: SafeArea(
            child: Column(children: [
          Wrap(spacing: 8, children: [
            FilledButton.icon(
                onPressed: saving ? null : () => edit(),
                icon: const Icon(Icons.add),
                label: const Text('Add block')),
            TextButton(
                onPressed: saving ? null : load, child: const Text('Copy day')),
            TextButton(
                onPressed: saving ? null : () => load(template: true),
                child: const Text('Apply template')),
            TextButton(
                onPressed: saving || blocks.isEmpty
                    ? null
                    : () => saveTemplate(blocks),
                child: const Text('Save day as template'))
          ]),
          Expanded(
              child: ReorderableListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: blocks.length,
                  onReorder: (a, b) {
                    if (b > a) b--;
                    final updated = [...blocks];
                    updated.insert(b, updated.removeAt(a));
                    try {
                      DayPlan(plan.id, plan.title, plan.date, updated)
                          .validate();
                      setState(() {
                        blocks
                          ..clear()
                          ..addAll(updated);
                      });
                    } catch (_) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text(
                              'Move relative blocks after their anchor.')));
                    }
                  },
                  itemBuilder: (ctx, i) {
                    final b = blocks[i], e = entries[i];
                    return Card(
                        key: ValueKey(b.id),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ListTile(
                                  title: Text(b.name),
                                  subtitle: Text(
                                      '${b.type} · ${clock(e.start)} – ${clock(e.latestEnd ?? e.end)} · ${b.minutes} min'),
                                  onTap: () => edit(b),
                                  trailing: PopupMenuButton<String>(
                                      onSelected: (v) {
                                        if (v == 'Duplicate') {
                                          setState(() {
                                            blocks.insert(
                                                i + 1,
                                                DayBlock.fromRow(
                                                    b.toRow()..['id'] = newId())
                                                  ..items.forEach((e) {
                                                    e.status = 'pending';
                                                    e.choice = null;
                                                  }));
                                          });
                                        }
                                        if (v == 'Save block as template') {
                                          saveTemplate([b]);
                                        }
                                        if (v == 'Remove') {
                                          setState(() {
                                            for (final x in blocks.where(
                                                (x) => x.after == b.id)) {
                                              detach(x,
                                                  entries[blocks.indexOf(x)]);
                                            }
                                            blocks.remove(b);
                                          });
                                        }
                                      },
                                      itemBuilder: (_) => [
                                            for (final v in [
                                              'Duplicate',
                                              'Save block as template',
                                              'Remove'
                                            ])
                                              PopupMenuItem(
                                                  value: v, child: Text(v))
                                          ])),
                              for (final g in b.groups)
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 0, 16, 10),
                                    child: Text(
                                        '${g.ordered ? 'In order' : 'Any order'} · ${g.items.map((e) => options.name(e) + (e.required ? '' : ' (optional)')).join(' → ')}'))
                            ]));
                  })),
          Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton(
                  onPressed: saving ? null : preview,
                  child: const Text('Preview day')))
        ])));
  }
}

class BlockEditor extends StatefulWidget {
  const BlockEditor(this.block, this.previous, this.options, this.store,
      {super.key});
  final DayBlock block;
  final List<DayBlock> previous;
  final PlanChoices options;
  final SQLitePilotStore store;
  @override
  State<BlockEditor> createState() => _BlockEditorState();
}

class _BlockEditorState extends State<BlockEditor> {
  late final b = widget.block;
  late var options = widget.options;
  final form = GlobalKey<FormState>();
  Future<void> add(PlanGroup g) async {
    final picked = <String>{};
    var query = '';
    final result = await showDialog<List<String>>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
                    title: const Text('Add items'),
                    content: SizedBox(
                        width: 400,
                        height: 380,
                        child: Column(children: [
                          TextField(
                              decoration: const InputDecoration(
                                  labelText: 'Search objects and lists'),
                              onChanged: (v) => update(() => query = v.trim())),
                          TextButton(
                              onPressed: () async {
                                final item = await editShared(
                                    ctx, widget.store, null,
                                    initial: query);
                                if (item == null || !ctx.mounted) return;
                                final fresh =
                                    await PlanChoices.load(widget.store);
                                if (ctx.mounted) {
                                  update(() {
                                    options = fresh;
                                    picked.add('object:${item.id}');
                                  });
                                }
                              },
                              child: const Text('Create now, define later')),
                          Expanded(
                              child: ListView(children: [
                            for (final entry in options.labels.entries.where(
                                (e) => e.value
                                    .toLowerCase()
                                    .contains(query.toLowerCase())))
                              CheckboxListTile(
                                  title: Text(entry.value),
                                  subtitle: Text(entry.key.startsWith('object:')
                                      ? options
                                          .objects[entry.key.substring(7)]!.kind
                                      : 'Choose when you reach this item'),
                                  value: picked.contains(entry.key),
                                  onChanged: (v) => update(() {
                                        if (!picked.add(entry.key)) {
                                          picked.remove(entry.key);
                                        }
                                      }))
                          ]))
                        ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Cancel')),
                      FilledButton(
                          onPressed: picked.isEmpty
                              ? null
                              : () => Navigator.pop(ctx, picked.toList()),
                          child: Text('Add (${picked.length})'))
                    ])));
    if (result != null && mounted) {
      setState(() => g.items.addAll(result.map((r) => PlanItem(r))));
    }
  }

  Widget number(String label, int value, ValueChanged<int> change,
          {bool positive = false}) =>
      SizedBox(
          width: 154,
          child: TextFormField(
              initialValue: '$value',
              decoration: InputDecoration(labelText: label),
              keyboardType: TextInputType.number,
              validator: (v) =>
                  (int.tryParse(v ?? '') ?? -1) < (positive ? 1 : 0) ||
                          (int.tryParse(v ?? '') ?? 0) > 1440
                      ? 'Up to 1440 min'
                      : null,
              onChanged: (v) => change(int.tryParse(v) ?? 0)));
  Widget order<T>(List<T> list, T value) {
    final i = list.indexOf(value);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
          tooltip: 'Move up',
          onPressed: i == 0
              ? null
              : () => setState(() => list.insert(i - 1, list.removeAt(i))),
          icon: const Icon(Icons.arrow_upward)),
      IconButton(
          tooltip: 'Move down',
          onPressed: i == list.length - 1
              ? null
              : () => setState(() => list.insert(i + 1, list.removeAt(i))),
          icon: const Icon(Icons.arrow_downward)),
      IconButton(
          tooltip: 'Remove',
          onPressed: () => setState(() => list.remove(value)),
          icon: const Icon(Icons.delete_outline))
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final start = TimeOfDay(hour: b.minute ~/ 60, minute: b.minute % 60);
    return Scaffold(
        appBar: AppBar(title: const Text('Edit block'), actions: [
          TextButton(
              onPressed: () {
                if (form.currentState!.validate()) {
                  if (b.minutes + b.window > 1440) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text(
                            'Keep duration and flexibility within 24 hours.')));
                    return;
                  }
                  b.groups.removeWhere((g) => g.items.isEmpty);
                  Navigator.pop(context, b);
                }
              },
              child: const Text('Done'))
        ]),
        body: Form(
            key: form,
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextFormField(
                          initialValue: b.name,
                          decoration:
                              const InputDecoration(labelText: 'Block name'),
                          onChanged: (v) => b.name = v.trim(),
                          validator: (v) =>
                              v!.trim().isEmpty ? 'Enter a name' : null),
                      TextFormField(
                          initialValue: b.type,
                          decoration: const InputDecoration(
                              labelText: 'Block type',
                              helperText:
                                  'Work, Break, Routine or your own type'),
                          onChanged: (v) => b.type = v.trim(),
                          validator: (v) =>
                              v!.trim().isEmpty ? 'Enter a type' : null),
                      if (widget.previous.isNotEmpty)
                        DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: b.after ?? '',
                            decoration:
                                const InputDecoration(labelText: 'Starts'),
                            items: [
                              const DropdownMenuItem(
                                  value: '', child: Text('At a clock time')),
                              for (final x in widget.previous)
                                DropdownMenuItem(
                                    value: x.id, child: Text('After ${x.name}'))
                            ],
                            onChanged: (v) =>
                                setState(() => b.after = v == '' ? null : v)),
                      if (b.after == null)
                        ListTile(
                            title: const Text('Earliest start'),
                            trailing: Text(start.format(context)),
                            onTap: () async {
                              final t = await showTimePicker(
                                  context: context, initialTime: start);
                              if (t != null) {
                                setState(
                                    () => b.minute = t.hour * 60 + t.minute);
                              }
                            })
                      else
                        number('Minutes after', b.offset, (n) => b.offset = n),
                      Wrap(spacing: 12, children: [
                        number(
                            'Duration (min)', b.minutes, (n) => b.minutes = n,
                            positive: true),
                        number('Start flexibility (min)', b.window,
                            (n) => b.window = n)
                      ]),
                      const Text('Use 0 for a fixed start.'),
                      for (final g in b.groups)
                        Card(
                            key: ObjectKey(g),
                            child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(children: [
                                  Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        DropdownButton(
                                            value: g.ordered,
                                            items: const [
                                              DropdownMenuItem(
                                                  value: true,
                                                  child: Text('In order')),
                                              DropdownMenuItem(
                                                  value: false,
                                                  child: Text('Any order'))
                                            ],
                                            onChanged: (v) =>
                                                setState(() => g.ordered = v!)),
                                        order(b.groups, g)
                                      ]),
                                  for (final i in g.items)
                                    Column(key: ObjectKey(i), children: [
                                      const Divider(),
                                      ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          title: Text(options.name(i)),
                                          subtitle: Text(i.status),
                                          trailing: order(g.items, i)),
                                      Wrap(
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          spacing: 8,
                                          children: [
                                            FilterChip(
                                                label: const Text('Required'),
                                                selected: i.required,
                                                onSelected: (v) => setState(
                                                    () => i.required = v)),
                                            number('Estimated min', i.minutes,
                                                (n) => i.minutes = n)
                                          ])
                                    ]),
                                  TextButton.icon(
                                      onPressed: () => add(g),
                                      icon: const Icon(Icons.add),
                                      label: const Text('Add items'))
                                ]))),
                      OutlinedButton(
                          onPressed: () =>
                              setState(() => b.groups.add(PlanGroup())),
                          child: const Text('Add group')),
                    ]))));
  }
}

class BlockGuidance extends StatefulWidget {
  const BlockGuidance(
      this.store, this.plan, this.block, this.options, this.session,
      {super.key, this.startBreak});
  final Future<void> Function()? startBreak;
  final SQLitePilotStore store;
  final DayPlan plan;
  final DayBlock block;
  final PlanChoices options;
  final PilotSession? session;
  @override
  State<BlockGuidance> createState() => _BlockGuidanceState();
}

class _BlockGuidanceState extends State<BlockGuidance> {
  bool busy = false;

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> act(PlanItem item, String command) => run(() async {
        final prior = DayPlan.fromRow(widget.plan.toRow());
        final draft = DayPlan.fromRow(prior.toRow());
        final block = draft.blocks.firstWhere((b) => b.id == widget.block.id);
        final updated =
            block.items.elementAt(widget.block.items.toList().indexOf(item));
        final options = widget.options, store = widget.store;
        if (command == 'choose' ||
            command == 'start' && !options.usable(item)) {
          final choices = options.eligible(item);
          if (choices.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text(
                    'No available options. Edit this block in Calendar.')));
            return;
          }
          final id = await showNamedOption(context,
              title: options.labels[item.ref] ?? 'Choose',
              options: [for (final o in choices) (o.id, o.title)]);
          if (id == null || !mounted) return;
          updated.choice = id;
        }
        if (command == 'start') {
          final o = options.objects[updated.selected]!;
          final times = await shortcuts(store, store.tracking);
          final current = await store.tracking.currentActivities();
          if (!mounted) return;
          final choice = await chooseEndings(context, store.tracking, current,
              times: times);
          if (choice == null || !mounted) return;
          await store.tracking.startActivities([
            CurrentActivity(
                id: newId(),
                title: o.title,
                startedAt: choice.at,
                taskId: o.subject.taskId,
                definitionId: o.subject.definitionId,
                context: widget.session?.mode ?? 'active')
          ],
              endIds: choice.ids,
              saveProgress: (db) =>
                  store.persistDay(db, draft, expected: prior));
        } else {
          if (command != 'choose') updated.status = command;
          if (command == 'pending') updated.choice = null;
          await store.saveDay(draft, expected: prior);
        }
        item.status = updated.status;
        item.choice = updated.choice;
      });

  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    final entry = widget.plan.schedule()[widget.plan.blocks.indexOf(b)];
    final eligible = b.available.toSet();
    // Flexibility extends the start window, not the block's time budget.
    final remaining = (entry.latestEnd ?? entry.end)
        .difference(DateTime.now())
        .inMinutes
        .clamp(0, b.minutes);
    final demand = b.items
        .where((i) => i.pending && i.required)
        .fold<int>(0, (total, i) => total + i.minutes);
    final session = widget.session;
    final onBreak = session?.mode == 'break';
    final plannedBreak = b.type.trim().toLowerCase() == 'break';
    final eligibleChoices = {
      for (final i in eligible)
        if (!i.ref.startsWith('object:'))
          i: widget.options.eligible(i).isNotEmpty
    };
    return Card(
        child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (plannedBreak && !onBreak)
                Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      Text('Scheduled break \u00b7 ${b.name}'),
                      if (widget.startBreak != null)
                        TextButton.icon(
                            onPressed:
                                busy ? null : () => run(widget.startBreak!),
                            icon: const Icon(Icons.free_breakfast_outlined),
                            label: const Text('Start break'))
                    ])
              else if (onBreak)
                Text(plannedBreak
                    ? 'On break \u00b7 ${b.name}'
                    : 'On break \u00b7 ${b.name} is scheduled'),
              if (demand > remaining)
                Text(
                    'Required items need ${demand - remaining} more min than remain.'),
              Text('${b.name} · $remaining min left',
                  style: Theme.of(context).textTheme.titleMedium),
              for (final group in b.groups) ...[
                if (group.items.length > 1 || b.groups.length > 1)
                  Text(group.ordered ? 'In order' : 'Any order',
                      style: Theme.of(context).textTheme.labelLarge),
                for (final item in group.items)
                  ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(widget.options.name(item)),
                      subtitle: Text([
                        item.required ? 'Required' : 'Optional',
                        if (!item.pending)
                          item.status
                        else if (!eligible.contains(item))
                          'Waiting'
                        else if (item.selected == null)
                          eligibleChoices[item] != true
                              ? 'No options. Edit in Calendar'
                              : 'Choose next'
                        else if (!widget.options.usable(item))
                          'Unavailable. Edit in Calendar'
                        else
                          'Ready',
                        if (item.selected != null &&
                            widget.options.usable(item))
                          widget.options.objects[item.selected]!.work
                      ].join(' · ')),
                      trailing: Wrap(children: [
                        if (eligible.contains(item) &&
                            (widget.options.usable(item) ||
                                (!item.ref.startsWith('object:') &&
                                    eligibleChoices[item] == true)))
                          IconButton(
                              tooltip: 'Start activity',
                              onPressed: busy ? null : () => act(item, 'start'),
                              icon: const Icon(Icons.play_arrow)),
                        PopupMenuButton<String>(
                            enabled: !busy,
                            onSelected: (v) => act(item, v),
                            itemBuilder: (_) => [
                                  if (!item.pending)
                                    const PopupMenuItem(
                                        value: 'pending', child: Text('Reset'))
                                  else if (item.choice != null)
                                    const PopupMenuItem(
                                        value: 'pending',
                                        child: Text('Clear choice')),
                                  if (item.pending && !eligible.contains(item))
                                    const PopupMenuItem(
                                        enabled: false,
                                        value: 'waiting',
                                        child: Text(
                                            'Finish earlier required items')),
                                  if (eligible.contains(item)) ...[
                                    if (!item.ref.startsWith('object:'))
                                      const PopupMenuItem(
                                          value: 'choose',
                                          child: Text('Choose item')),
                                    if (widget.options.usable(item))
                                      const PopupMenuItem(
                                          value: 'done',
                                          child: Text('Mark complete')),
                                    const PopupMenuItem(
                                        value: 'skipped', child: Text('Skip'))
                                  ]
                                ])
                      ]))
              ]
            ])));
  }
}
