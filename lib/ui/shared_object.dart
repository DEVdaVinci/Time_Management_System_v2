import 'package:flutter/material.dart';
import '../data/sqlite_pilot_store.dart';
import '../domain/day_plan.dart';
import '../domain/planning.dart';
import '../domain/pilot_store.dart' hide Row;

import 'activity_log_editor.dart';

class SharedObject {
  const SharedObject(this.id, this.title, this.kind, this.work, this.rule,
      {this.steps = const [], this.archived = false});
  final String id, title, kind, work;
  final WorkRule rule;
  final List<String> steps;
  final bool archived;
  LogSubject get subject => kind == 'task'
      ? LogSubject(title, taskId: id)
      : LogSubject(title, definitionId: id);
  String display(String custom) => custom == title ? title : '$custom · $title';
}

Future<Map<String, SharedObject>> sharedObjects(SQLitePilotStore store,
    {WorkIndex? workIndex,
    List<PilotTask>? tasks,
    List<WorkDefinition>? definitions}) async {
  final allTasks = tasks ?? await store.tasks();
  final defs = definitions ?? await store.planning.definitions();
  final names = {for (final d in defs) d.id: d.title};
  final index =
      workIndex ?? await store.workIndex(tasks: allTasks, definitions: defs);
  return {
    for (final t in allTasks)
      t.id: SharedObject(t.id, t.title, 'task', index.explain(t.id),
          index.rules[t.id] ?? WorkRule.automatic,
          steps: t.steps.map((s) => s.title).toList(), archived: t.archived),
    for (final d in defs)
      d.id: SharedObject(d.id, d.title, d.kind.name, index.explain(d.id),
          index.rules[d.id] ?? WorkRule.automatic,
          steps: [
            for (final c in d.components) names[c.childId] ?? 'Unavailable'
          ],
          archived: d.archived)
  };
}

Future<SharedObject?> editShared(
    BuildContext context, SQLitePilotStore store, SharedObject? object,
    {String initial = ''}) async {
  var title = (object?.title ?? initial).trim();
  var kind = object?.kind ?? 'undefined';
  var rule = object?.rule ?? WorkRule.automatic;
  String? error;
  bool busy = false;
  final id = object?.id ?? newId();
  return showDialog<SharedObject>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => PopScope(
              canPop: !busy,
              child: AlertDialog(
                  title: Text(object == null
                      ? 'Create now, define later'
                      : 'Edit shared definition'),
                  content: SingleChildScrollView(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextFormField(
                        initialValue: title,
                        enabled: !busy,
                        autofocus: object == null,
                        decoration: const InputDecoration(labelText: 'Name'),
                        onChanged: (v) => update(() => title = v.trim())),
                    DropdownButtonFormField<String>(
                        value: kind,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Type'),
                        items: [
                          for (final entry in const {
                            'undefined': 'Undefined',
                            'action': 'Action',
                            'activity': 'Activity',
                            'task': 'Task'
                          }.entries)
                            DropdownMenuItem(
                                value: entry.key, child: Text(entry.value))
                        ],
                        onChanged: !busy &&
                                (object == null || object.kind == 'undefined')
                            ? (v) => update(() => kind = v!)
                            : null),
                    DropdownButtonFormField<WorkRule>(
                        value: rule,
                        decoration: const InputDecoration(labelText: 'Work'),
                        items: const [
                          DropdownMenuItem(
                              value: WorkRule.automatic,
                              child: Text('Automatic')),
                          DropdownMenuItem(
                              value: WorkRule.include,
                              child: Text('Counts as Work')),
                          DropdownMenuItem(
                              value: WorkRule.exclude,
                              child: Text('Doesn’t count as Work'))
                        ],
                        isExpanded: true,
                        onChanged:
                            busy ? null : (v) => update(() => rule = v!)),
                    if (object != null)
                      const Text(
                          'Changes apply to every use, including past logs. Each log keeps its own notes and custom title.'),
                    if (error != null) Text(error!)
                  ])),
                  actions: [
                    TextButton(
                        onPressed: busy ? null : () => Navigator.pop(ctx),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: busy || title.isEmpty
                            ? null
                            : () async {
                                update(() => busy = true);
                                try {
                                  await store.saveShared(id, title, kind, rule);
                                  final saved =
                                      (await sharedObjects(store))[id];
                                  if (ctx.mounted) Navigator.pop(ctx, saved);
                                } catch (e) {
                                  if (ctx.mounted) {
                                    update(() {
                                      error = e.toString();
                                      busy = false;
                                    });
                                  }
                                }
                              },
                        child: const Text('Save definition'))
                  ]))));
}
