import 'dart:async';
import 'package:flutter/material.dart';
import '../data/planning_store.dart';
import '../data/sqlite_pilot_store.dart';
import 'shared_object.dart';
import '../data/template_store.dart';
import '../data/organization_store.dart';
import 'object_selector.dart';
import 'organization_home.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/planning.dart';
import '../domain/templates.dart';

Future<SelectableObject?> createWorkDefinition(
  BuildContext context, {
  required PlanningStore store,
  required PilotStore pilot,
  OrganizationStore? organization,
  required WorkKind kind,
}) =>
    Navigator.push<SelectableObject>(
        context,
        MaterialPageRoute(
            builder: (_) => PlanningHome(
                store: store,
                pilot: pilot,
                organization: organization,
                initialKind: kind)));

Future<SelectableObject?> createGoal(
  BuildContext context, {
  required PlanningStore store,
  required PilotStore pilot,
  OrganizationStore? organization,
}) =>
    Navigator.push<SelectableObject>(
        context,
        MaterialPageRoute(
            builder: (_) => PlanningHome(
                store: store,
                pilot: pilot,
                organization: organization,
                initialGoal: true)));

class PlanningHome extends StatefulWidget {
  const PlanningHome(
      {super.key,
      required this.store,
      required this.pilot,
      this.templates,
      this.organization,
      this.initialKind,
      this.initialGoal = false});
  final PlanningStore store;
  final PilotStore pilot;
  final TemplateStore? templates;
  final OrganizationStore? organization;
  final WorkKind? initialKind;
  final bool initialGoal;
  @override
  State<PlanningHome> createState() => _PlanningHomeState();
}

class _PlanningHomeState extends State<PlanningHome> {
  OrganizationSnapshot organization = const OrganizationSnapshot();
  bool _openedInitialEditor = false;
  List<WorkDefinition> definitions = [];
  List<Goal> goals = [];
  List<LifePeriod> periods = [];
  List<FocusList> focusLists = [];
  List<PilotTask> tasks = [];
  List<RoutineTemplate> routines = [];
  StreamSubscription<void>? _planningSub, _pilotSub;
  int _generation = 0;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _planningSub = widget.store.changes.listen((_) => _refresh());
    _pilotSub = widget.pilot.changes.listen((_) => _refresh());
    _refresh();
  }

  @override
  void dispose() {
    _planningSub?.cancel();
    _pilotSub?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    try {
      final nextDefinitions = await widget.store.definitions();
      final nextGoals = await widget.store.goals();
      final nextPeriods = await widget.store.periods();
      final nextFocus = await widget.store.focusLists();
      final nextTasks = await widget.pilot.tasks();
      final nextRoutines =
          await widget.templates?.templates() ?? <RoutineTemplate>[];
      final nextOrganization =
          await widget.organization?.snapshot() ?? const OrganizationSnapshot();
      if (!mounted || generation != _generation) return;
      setState(() {
        definitions = nextDefinitions;
        goals = nextGoals;
        periods = nextPeriods;
        focusLists = nextFocus;
        tasks = nextTasks;
        routines = nextRoutines;
        organization = nextOrganization;
        _loading = false;
        _error = null;
      });
      if (widget.initialKind != null && !_openedInitialEditor) {
        _openedInitialEditor = true;
        final item = await _editDefinition(null, widget.initialKind);
        if (mounted) {
          Navigator.pop(context, item == null ? null : _selectable(item));
        }
      } else if (widget.initialGoal && !_openedInitialEditor) {
        _openedInitialEditor = true;
        final item = await _editGoal();
        if (mounted) {
          Navigator.pop(context, item == null ? null : _selectableGoal(item));
        }
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Widget _section(String heading, VoidCallback add, List<Widget> rows) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
              child:
                  Text(heading, style: Theme.of(context).textTheme.titleLarge)),
          TextButton.icon(
              onPressed: add,
              icon: const Icon(Icons.add),
              label: const Text('Add')),
        ]),
        if (rows.isEmpty)
          const Padding(
              padding: EdgeInsets.all(16), child: Text('Nothing added yet.')),
        ...rows,
        const Divider(),
      ]);

  @override
  Widget build(BuildContext context) {
    final graph = GoalGraph(goals, tasks);
    final focus =
        resolveFocus(DateTime.now(), focusLists, graph, WorkGraph(definitions));
    return Scaffold(
      appBar: AppBar(title: const Text('Plan')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              if (_error != null)
                ListTile(
                    title: Text(_error!),
                    trailing: IconButton(
                        onPressed: _refresh, icon: const Icon(Icons.refresh))),
              _section('Goals', () => _editGoal(), [
                for (final goal in goals)
                  Card(
                      child: ListTile(
                          title: Text(goal.title),
                          subtitle: Text([
                            if (goal.milestone) 'Milestone',
                            if (goal.completed) 'Marked complete',
                            ...goal.criteria.map((criterion) {
                              final r = graph.result(criterion);
                              final displayUnit =
                                  '${criterion.unit}${criterion.measurementMode.unitSuffix}';
                              final unit =
                                  displayUnit.isEmpty ? '' : ' $displayUnit';
                              final comparison = switch (criterion.comparison) {
                                Comparison.atLeast => '≥',
                                Comparison.atMost => '≤',
                                Comparison.equal => '='
                              };
                              final measured = criterion.method ==
                                  CriterionMethod.measurement;
                              return [
                                criterion.title,
                                if (measured)
                                  '${criterion.measurementMode.isRate ? 'Rate' : 'Observed'} ${r.value == null ? '—' : r.value!.toStringAsFixed(2)}$unit',
                                if (measured &&
                                    criterion.measurementMode.isRate)
                                  criterion.measurementMode.label,
                                if (measured && criterion.target != null)
                                  'Target $comparison ${criterion.target}$unit',
                                if (r.progress != null)
                                  '${r.progress!.toStringAsFixed(0)}%',
                                if (r.count != null) '${r.count}/${r.total}',
                                if (r.met != null) r.met! ? 'met' : 'unmet',
                              ].join(' · ');
                            })
                          ].join('\n')),
                          onTap: () => _editGoal(goal),
                          trailing: const Icon(Icons.chevron_right))),
              ]),
              _section('Activities & actions', () => _editDefinition(), [
                if (definitions.any((definition) =>
                    !definition.archived &&
                    definition.kind != WorkKind.undefined))
                  OutlinedButton.icon(
                      onPressed: () => _instantiate(),
                      icon: const Icon(Icons.playlist_add),
                      label: const Text('Create task from definitions')),
                for (final definition in definitions)
                  Card(
                      child: ListTile(
                          title: Text(definition.title),
                          subtitle: Text(
                              '${definition.kind.name} · ${definition.components.length} steps'
                              '${definition.archived ? ' · archived' : ''}'),
                          onTap: definition.kind == WorkKind.undefined
                              ? () => _shared(definition)
                              : () => _editDefinition(definition),
                          leading: widget.pilot is SQLitePilotStore
                              ? IconButton(
                                  tooltip: 'Edit shared definition',
                                  onPressed: () => _shared(definition),
                                  icon: const Icon(Icons.link))
                              : null,
                          trailing: IconButton(
                              tooltip: 'Create task from definition',
                              onPressed: definition.archived ||
                                      definition.kind == WorkKind.undefined
                                  ? null
                                  : () => _instantiate(definition),
                              icon: const Icon(Icons.playlist_add)))),
              ]),
              _section('Life Plan', () => _editPeriod(), [
                for (final period in periods)
                  Card(
                      child: ListTile(
                          title: Text(period.title),
                          subtitle: Text(
                              '${_date(period.start)} – ${_date(period.end.subtract(const Duration(days: 1)))}\n'
                              '${period.goalIds.length} goals · ${period.desiredStates.length} desired states'
                              '${period.templateIds.isEmpty ? '' : '\nRoutines: ${period.templateIds.map((id) => routines.where((routine) => routine.id == id).map((routine) => routine.title).firstOrNull ?? 'Unavailable template').join(', ')}'}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editPeriod(period))),
              ]),
              _section('Focus Lists · ${focus.included.length} relevant now',
                  () => _editFocus(), [
                if (focus.sources.isNotEmpty)
                  OutlinedButton.icon(
                      onPressed: () =>
                          _showFocusPreview(DateTime.now(), focusLists),
                      icon: const Icon(Icons.account_tree_outlined),
                      label: const Text('Preview current relevance')),
                for (final list in focusLists)
                  Card(
                      child: ListTile(
                          title: Text(list.title),
                          subtitle: Text('${list.items.length} rules · '
                              '${_date(list.start)} – ${_date(list.end.subtract(const Duration(days: 1)))}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _editFocus(list))),
              ])
            ]),
    );
  }

  String _date(DateTime date) =>
      MaterialLocalizations.of(context).formatCompactDate(date);

  SelectableObject _selectable(WorkDefinition item) => SelectableObject(
      ref: ObjectRef(
          item.kind == WorkKind.action
              ? OrganizationKind.action
              : OrganizationKind.activity,
          item.id),
      title: item.title,
      subtitle: item.description);

  Future<List<ObjectRef>?> _selectDefinitions({
    required Iterable<WorkDefinition> options,
    required Set<OrganizationKind> kinds,
    Set<ObjectRef> selected = const {},
    required String title,
    bool multiple = true,
  }) async {
    return showObjectSelector(context,
        objects: options.map(_selectable).toList(),
        organization: organization,
        allowedKinds: kinds,
        selected: selected,
        title: title,
        multiple: multiple, onCreate: (kind) async {
      final created = await _editDefinition(
          null,
          kind == OrganizationKind.action
              ? WorkKind.action
              : WorkKind.activity);
      if (created == null) return null;
      if (mounted) await _refresh();
      return _selectable(created);
    });
  }

  Future<WorkDefinition?> _editDefinition(
      [WorkDefinition? original, WorkKind? initialKind]) async {
    final title = TextEditingController(text: original?.title);
    final description = TextEditingController(text: original?.description);
    var kind = original?.kind ?? initialKind ?? WorkKind.action;
    final id = original?.id ?? newId();
    ObjectRef ref() => ObjectRef(
        kind == WorkKind.action
            ? OrganizationKind.action
            : OrganizationKind.activity,
        id);
    var assignment = organization.assignmentFor(ref());
    WorkDefinition? result;
    var archived = original?.archived ?? false;
    final components = [...?original?.components];
    final alternatives = [...?original?.alternatives];
    await _editor(
      heading: original == null ? 'New work definition' : 'Edit definition',
      fields: (update) => [
        _text(title, 'Title'),
        _text(description, 'Description'),
        DropdownButtonFormField<WorkKind>(
            value: kind,
            decoration: const InputDecoration(labelText: 'Kind'),
            items: WorkKind.values
                .where((k) => k != WorkKind.undefined || kind == k)
                .map((k) => DropdownMenuItem(value: k, child: Text(k.name)))
                .toList(),
            onChanged: initialKind != null || original != null
                ? null
                : (value) => update(() {
                      kind = value!;
                      alternatives.clear();
                    })),
        if (widget.organization != null)
          OrganizationFields(
              snapshot: organization,
              value: assignment,
              onChanged: (v) => update(() => assignment = v)),
        SwitchListTile(
            title: const Text('Archived'),
            value: archived,
            onChanged: (value) => update(() => archived = value)),
        const Text('Ordered components'),
        for (var i = 0; i < components.length; i++)
          ListTile(
              title: Text(_definitionName(components[i].childId)),
              subtitle: Text(components[i].required ? 'Required' : 'Optional'),
              leading: IconButton(
                  icon: Icon(components[i].required
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked),
                  onPressed: () => update(() {
                        final previous = components[i];
                        components[i] = WorkComponent(
                            childId: previous.childId,
                            required: !previous.required);
                      })),
              trailing: IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close),
                  onPressed: () => update(() => components.removeAt(i)))),
        if (widget.organization != null)
          OutlinedButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add component'),
              onPressed: () async {
                final chosen = await _selectDefinitions(
                    options: definitions.where((d) =>
                        !d.archived &&
                        d.kind != WorkKind.undefined &&
                        d.id != id &&
                        !components.any((c) => c.childId == d.id)),
                    kinds: {
                      OrganizationKind.action,
                      if (kind == WorkKind.activity) OrganizationKind.activity
                    },
                    title: 'Select components');
                if (chosen != null && mounted) {
                  update(() {
                    alternatives.clear();
                    components.addAll(
                        chosen.map((ref) => WorkComponent(childId: ref.id)));
                  });
                }
              })
        else
          _addChoice(
              'Add component',
              definitions
                  .where((d) =>
                      !d.archived &&
                      d.kind != WorkKind.undefined &&
                      d.id != original?.id &&
                      (kind == WorkKind.activity || d.kind == WorkKind.action))
                  .map((d) => (d.id, d.title))
                  .toList(),
              (id) => update(() {
                    alternatives.clear();
                    components.add(WorkComponent(childId: id));
                  })),
        if (kind == WorkKind.action && components.isEmpty) ...[
          const Text('Eligible alternatives'),
          if (widget.organization != null)
            OutlinedButton(
                onPressed: () async {
                  final chosen = await _selectDefinitions(
                      options: definitions.where((d) =>
                          d.id != id &&
                          d.kind == WorkKind.action &&
                          d.alternatives.isEmpty &&
                          !d.archived),
                      kinds: {OrganizationKind.action},
                      selected: alternatives
                          .map((id) => ObjectRef(OrganizationKind.action, id))
                          .toSet(),
                      title: 'Select eligible alternatives');
                  if (chosen != null && mounted) {
                    update(() {
                      alternatives
                        ..clear()
                        ..addAll(chosen.map((ref) => ref.id));
                    });
                  }
                },
                child: Text(alternatives.isEmpty
                    ? 'Select alternatives'
                    : alternatives.map(_definitionName).join(', ')))
          else
            _choices(
                definitions
                    .where((d) =>
                        d.id != original?.id &&
                        d.kind == WorkKind.action &&
                        d.alternatives.isEmpty &&
                        !d.archived)
                    .map((d) => (d.id, d.title)),
                alternatives,
                update),
        ],
      ],
      save: () async {
        final item = WorkDefinition(
            id: id,
            title: title.text.trim(),
            description: description.text.trim(),
            kind: kind,
            standalone: original?.standalone ?? false,
            archived: archived,
            components: components,
            alternatives: alternatives);
        await widget.store.saveDefinition(item);
        await widget.organization?.saveAssignment(OrganizationAssignment(
            ref: ref(),
            categoryId: assignment.categoryId,
            tagIds: assignment.tagIds));
        result = item;
      },
    );
    title.dispose();
    description.dispose();
    return result;
  }

  Future<void> _shared(WorkDefinition item) async {
    final source = widget.pilot;
    if (source is! SQLitePilotStore) return;
    final o = (await sharedObjects(source))[item.id];
    if (mounted && o != null) await editShared(context, source, o);
  }

  String _definitionName(String id) =>
      definitions.where((d) => d.id == id).map((d) => d.title).firstOrNull ??
      id;

  Future<void> _instantiate([WorkDefinition? definition]) async {
    final title = TextEditingController(text: definition?.title ?? '');
    final selectedRoots = <String>[if (definition != null) definition.id];
    final map = {for (final d in definitions) d.id: d};
    final selections = <String, String>{};
    List<WorkDefinition> needed() {
      final result = <String, WorkDefinition>{};
      final visited = <String>{};
      void visit(String id) {
        if (!visited.add(id)) return;
        final item = map[id];
        if (item == null) return;
        if (item.alternatives.isNotEmpty) {
          result[id] = item;
          final selected = selections[id];
          if (selected != null && item.alternatives.contains(selected)) {
            visit(selected);
          }
        }
        for (final child in item.components) {
          visit(child.childId);
        }
      }

      for (final root in selectedRoots) {
        visit(root);
      }
      return result.values.toList();
    }

    await _editor(
        heading: 'Create task',
        fields: (update) => [
              _text(title, 'Task title'),
              const Text('Activities and direct Actions'),
              if (widget.organization != null)
                OutlinedButton(
                    onPressed: () async {
                      final chosen = await _selectDefinitions(
                          options: definitions.where((d) =>
                              !d.archived && d.kind != WorkKind.undefined),
                          kinds: {
                            OrganizationKind.action,
                            OrganizationKind.activity
                          },
                          selected: selectedRoots
                              .map((id) => _selectable(map[id]!).ref)
                              .toSet(),
                          title: 'Select activities and direct actions');
                      if (chosen != null && mounted) {
                        update(() {
                          for (final d in definitions) {
                            map[d.id] = d;
                          }
                          selectedRoots
                            ..clear()
                            ..addAll(chosen.map((r) => r.id));
                        });
                      }
                    },
                    child: Text(selectedRoots.isEmpty
                        ? 'Select definitions'
                        : selectedRoots.map(_definitionName).join(', ')))
              else
                _choices(
                    definitions
                        .where((item) =>
                            !item.archived && item.kind != WorkKind.undefined)
                        .map((item) =>
                            (item.id, '${item.title} · ${item.kind.name}')),
                    selectedRoots,
                    update),
              for (final slot in needed())
                DropdownButtonFormField<String>(
                    value: selections[slot.id],
                    decoration: InputDecoration(
                        labelText: 'Alternative for ${slot.title}'),
                    items: slot.alternatives
                        .where((id) => map[id]?.archived == false)
                        .map((id) => DropdownMenuItem(
                            value: id, child: Text(_definitionName(id))))
                        .toList(),
                    onChanged: (value) =>
                        update(() => selections[slot.id] = value!)),
            ],
        save: () async {
          if (title.text.trim().isEmpty) {
            throw ArgumentError('Enter a task title.');
          }
          final steps = WorkGraph(definitions)
              .snapshotSteps(selectedRoots, selections: selections);
          await widget.pilot.saveTask(PilotTask(
              id: newId(),
              title: title.text.trim(),
              steps: steps,
              actionCompletion: requiredLeafSteps(steps).isNotEmpty));
        });
    title.dispose();
  }

  SelectableObject _selectableGoal(Goal goal) => SelectableObject(
      ref: ObjectRef(OrganizationKind.goal, goal.id),
      title: goal.title,
      subtitle: goal.description);

  Future<Goal?> _editGoal([Goal? original]) async {
    final title = TextEditingController(text: original?.title);
    final description = TextEditingController(text: original?.description);
    final parents = [...?original?.parentIds];
    final linkedTasks = [...?original?.taskIds];
    final criteria = [...?original?.criteria];
    var milestone = original?.milestone ?? false;
    var completed = original?.completed ?? false;
    var target = original?.targetAt;
    final id = original?.id ?? newId();
    var assignment =
        organization.assignmentFor(ObjectRef(OrganizationKind.goal, id));
    Goal? result;
    await _editor(
        heading: original == null ? 'New goal' : 'Edit goal',
        fields: (update) => [
              _text(title, 'Title'),
              _text(description, 'Purpose or description'),
              if (widget.organization != null)
                OrganizationFields(
                    snapshot: organization,
                    value: assignment,
                    onChanged: (v) => update(() => assignment = v)),
              SwitchListTile(
                  title: const Text('Milestone'),
                  value: milestone,
                  onChanged: (v) => update(() => milestone = v)),
              if (criteria.isEmpty)
                SwitchListTile(
                    title: const Text('Completed'),
                    value: completed,
                    onChanged: (v) => update(() => completed = v)),
              ListTile(
                  title: Text(target == null
                      ? 'Target date (optional)'
                      : _date(target!)),
                  trailing: IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => update(() => target = null)),
                  onTap: () async {
                    final picked = await _pickDate(target ?? DateTime.now());
                    if (picked != null) update(() => target = picked);
                  }),
              const Text('Parent goals'),
              if (widget.organization != null)
                OutlinedButton(
                    onPressed: () async {
                      final chosen = await showObjectSelector(context,
                          objects: goals
                              .where((g) => g.id != id)
                              .map(_selectableGoal)
                              .toList(),
                          organization: organization,
                          title: 'Select parent goals',
                          allowedKinds: {OrganizationKind.goal},
                          selected: parents
                              .map((id) => ObjectRef(OrganizationKind.goal, id))
                              .toSet(), onCreate: (_) async {
                        final goal = await _editGoal();
                        if (goal == null) return null;
                        if (mounted) await _refresh();
                        return _selectableGoal(goal);
                      });
                      if (chosen != null && mounted) {
                        update(() {
                          parents
                            ..clear()
                            ..addAll(chosen.map((ref) => ref.id));
                        });
                      }
                    },
                    child: Text(parents.isEmpty
                        ? 'Select parent goals'
                        : goals
                            .where((g) => parents.contains(g.id))
                            .map((g) => g.title)
                            .join(', ')))
              else
                _choices(
                    goals
                        .where((g) => g.id != original?.id)
                        .map((g) => (g.id, g.title)),
                    parents,
                    update),
              const Text('Contributing tasks'),
              if (widget.organization != null)
                OutlinedButton(
                    onPressed: () async {
                      final chosen = await showObjectSelector(context,
                          objects: tasks
                              .map((t) => SelectableObject(
                                  ref: ObjectRef(OrganizationKind.task, t.id),
                                  title: t.title,
                                  subtitle: t.description))
                              .toList(),
                          organization: organization,
                          title: 'Select contributing tasks',
                          allowedKinds: {OrganizationKind.task},
                          selected: linkedTasks
                              .map((id) => ObjectRef(OrganizationKind.task, id))
                              .toSet());
                      if (chosen != null && mounted) {
                        update(() {
                          linkedTasks
                            ..clear()
                            ..addAll(chosen.map((ref) => ref.id));
                        });
                      }
                    },
                    child: Text(linkedTasks.isEmpty
                        ? 'Select tasks'
                        : tasks
                            .where((t) => linkedTasks.contains(t.id))
                            .map((t) => t.title)
                            .join(', ')))
              else
                _choices(
                    tasks.map((t) => (t.id, t.title)), linkedTasks, update),
              const Text('Criteria'),
              for (var i = 0; i < criteria.length; i++)
                ListTile(
                    title: Text(criteria[i].title),
                    subtitle: Text(
                        '${criteria[i].kind.name} · ${criteria[i].method.name}'),
                    onTap: () async {
                      final next = await _criterion(
                          criteria[i], linkedTasks, original?.id);
                      if (next != null) update(() => criteria[i] = next);
                    },
                    trailing: IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Remove criterion',
                        onPressed: () => update(() => criteria.removeAt(i)))),
              OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Add criterion'),
                  onPressed: () async {
                    final next =
                        await _criterion(null, linkedTasks, original?.id);
                    if (next != null) update(() => criteria.add(next));
                  }),
            ],
        save: () async {
          final item = Goal(
              id: id,
              title: title.text.trim(),
              description: description.text.trim(),
              parentIds: parents,
              taskIds: linkedTasks,
              milestone: milestone,
              targetAt: target,
              criteria: criteria,
              completed: completed);
          await widget.store.saveGoal(item);
          await widget.organization?.saveAssignment(assignment);
          result = item;
        });
    title.dispose();
    description.dispose();
    return result;
  }

  Future<GoalCriterion?> _criterion(
      GoalCriterion? original, List<String> linkedTasks, String? goalId) async {
    final title = TextEditingController(text: original?.title);
    final manual =
        TextEditingController(text: original?.manualProgress?.toString());
    final target = TextEditingController(text: original?.target?.toString());
    final baseline =
        TextEditingController(text: original?.baseline?.toString());
    final unit = TextEditingController(text: original?.unit);
    final observation = TextEditingController();
    final observationNote = TextEditingController();
    var observedAt = DateTime.now();
    var kind = original?.kind ?? CriterionKind.discrete;
    var method = original?.method ?? CriterionMethod.manual;
    var measurementMode =
        original?.measurementMode ?? MeasurementMode.latestValue;
    var comparison = original?.comparison ?? Comparison.atLeast;
    var required = original?.required ?? true;
    final taskIds = [...?original?.taskIds], goalIds = [...?original?.goalIds];
    final observations = [...?original?.observations];
    final descendants = goalId == null
        ? <String>{}
        : GoalGraph(goals, tasks).descendants(goalId);
    final allowedTasks = {
      ...linkedTasks,
      for (final g in goals.where((g) => descendants.contains(g.id)))
        ...g.taskIds
    };
    GoalCriterion? result;
    await _editor(
        heading: 'Criterion',
        fields: (update) => [
              _text(title, 'Title'),
              DropdownButtonFormField<CriterionKind>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'Type'),
                  items: CriterionKind.values
                      .map((v) =>
                          DropdownMenuItem(value: v, child: Text(v.name)))
                      .toList(),
                  onChanged: (v) => update(() => kind = v!)),
              DropdownButtonFormField<CriterionMethod>(
                  value: method,
                  decoration:
                      const InputDecoration(labelText: 'Progress source'),
                  items: CriterionMethod.values
                      .map((v) =>
                          DropdownMenuItem(value: v, child: Text(v.name)))
                      .toList(),
                  onChanged: (v) => update(() => method = v!)),
              SwitchListTile(
                  title: const Text('Required'),
                  value: required,
                  onChanged: (v) => update(() => required = v)),
              if (method == CriterionMethod.manual)
                _number(manual, 'Progress (0–100%)'),
              if (method == CriterionMethod.count) ...[
                const Text('Tasks to count'),
                _choices(
                    tasks
                        .where((t) => allowedTasks.contains(t.id))
                        .map((t) => (t.id, t.title)),
                    taskIds,
                    update),
                const Text('Subgoals to count'),
                _choices(
                    goals
                        .where((g) => descendants.contains(g.id))
                        .map((g) => (g.id, g.title)),
                    goalIds,
                    update),
              ],
              if (method == CriterionMethod.measurement) ...[
                DropdownButtonFormField<MeasurementMode>(
                    value: measurementMode,
                    decoration: const InputDecoration(
                        labelText: 'Evaluate measurement'),
                    items: MeasurementMode.values
                        .map((mode) => DropdownMenuItem(
                            value: mode, child: Text(mode.label)))
                        .toList(),
                    onChanged: (mode) => update(() => measurementMode = mode!)),
                if (measurementMode.isRate)
                  Text(
                      'Signed change over the latest two observations. Threshold and baseline are in ${unit.text}${measurementMode.unitSuffix}. Average month = 30.4375 days, average year = 365.25 days.'),
                _number(
                    target, measurementMode.isRate ? 'Target rate' : 'Target'),
                _number(
                    baseline,
                    measurementMode.isRate
                        ? 'Baseline rate (optional)'
                        : 'Baseline (optional)'),
                _text(unit, 'Observation units'),
                DropdownButtonFormField<Comparison>(
                    value: comparison,
                    decoration: const InputDecoration(labelText: 'Comparison'),
                    items: Comparison.values
                        .map((v) =>
                            DropdownMenuItem(value: v, child: Text(v.name)))
                        .toList(),
                    onChanged: (v) => update(() => comparison = v!)),
                for (final item in observations)
                  ListTile(
                      title: Text('${item.value} ${unit.text}'),
                      subtitle: Text([
                        _date(item.at),
                        if (item.note.isNotEmpty) item.note,
                      ].join('\n'))),
                _number(observation, 'Add observation (optional)'),
                ListTile(
                    title: const Text('Observation date'),
                    subtitle: Text(_date(observedAt)),
                    onTap: () async {
                      final picked = await _pickDate(observedAt);
                      if (picked != null) {
                        final now = DateTime.now();
                        update(() => observedAt = DateTime(
                            picked.year,
                            picked.month,
                            picked.day,
                            now.hour,
                            now.minute,
                            now.second));
                      }
                    }),
                _text(observationNote,
                    'Observation note or exception (optional)'),
              ],
            ],
        save: () async {
          if (title.text.trim().isEmpty) {
            throw ArgumentError('Enter a criterion title.');
          }
          final progress = _parse(manual.text);
          if (progress != null && (progress < 0 || progress > 100)) {
            throw ArgumentError('Enter 0–100.');
          }
          final value = _parse(observation.text);
          result = GoalCriterion(
              id: original?.id ?? newId(),
              title: title.text.trim(),
              kind: kind,
              method: method,
              required: required,
              manualProgress: progress,
              target: _parse(target.text),
              baseline: _parse(baseline.text),
              unit: unit.text.trim(),
              measurementMode: measurementMode,
              comparison: comparison,
              taskIds: method == CriterionMethod.count ? taskIds : [],
              goalIds: method == CriterionMethod.count ? goalIds : [],
              observations: [
                ...observations,
                if (value != null)
                  Measurement(
                      at: observedAt,
                      value: value,
                      note: observationNote.text.trim())
              ]);
        });
    for (final c in [
      title,
      manual,
      target,
      baseline,
      unit,
      observation,
      observationNote
    ]) {
      c.dispose();
    }
    return result;
  }

  Future<void> _editPeriod([LifePeriod? original]) async {
    final title = TextEditingController(text: original?.title);
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    var start = original?.start ?? startOfDay;
    var end = original?.end ?? DateTime(now.year, now.month, now.day + 7);
    var parent = original?.parentId;
    final goalIds = [...?original?.goalIds],
        focusIds = [...?original?.focusIds];
    final templateIds = [...?original?.templateIds];
    final states = [...?original?.desiredStates];
    await _editor(
        heading: original == null ? 'New life period' : 'Edit life period',
        fields: (update) => [
              _text(title, 'Title'),
              _range(
                  start,
                  end,
                  (s, e) => update(() {
                        start = s;
                        end = e;
                      })),
              DropdownButtonFormField<String>(
                  value: parent ?? '',
                  decoration: const InputDecoration(labelText: 'Parent period'),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('None')),
                    ...periods.where((p) => p.id != original?.id).map((p) =>
                        DropdownMenuItem(value: p.id, child: Text(p.title)))
                  ],
                  onChanged: (v) => update(() => parent = v == '' ? null : v)),
              const Text('Goals'),
              _choices(goals.map((g) => (g.id, g.title)), goalIds, update),
              const Text('Focus Lists'),
              _choices(
                  focusLists.map((f) => (f.id, f.title)), focusIds, update),
              if (widget.templates != null) ...[
                const Text('Routines and schedule templates'),
                if (routines.isEmpty)
                  const Text('Create a schedule template to link it here.'),
                _choices(routines.map((routine) => (routine.id, routine.title)),
                    templateIds, update),
              ],
              const Text('Desired states'),
              for (var i = 0; i < states.length; i++)
                ListTile(
                    title: Text(states[i].category),
                    subtitle: Text(states[i].value == null
                        ? states[i].description
                        : '${states[i].value} ${states[i].unit}'),
                    onTap: () async {
                      final result = await _desiredState(states[i]);
                      if (result != null) update(() => states[i] = result);
                    },
                    trailing: IconButton(
                        tooltip: 'Remove desired state',
                        icon: const Icon(Icons.close),
                        onPressed: () => update(() => states.removeAt(i)))),
              OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Add desired state'),
                  onPressed: () async {
                    final result = await _desiredState();
                    if (result != null) update(() => states.add(result));
                  }),
            ],
        save: () => widget.store.savePeriod(LifePeriod(
            id: original?.id ?? newId(),
            title: title.text.trim(),
            start: start,
            end: end,
            parentId: parent,
            goalIds: goalIds,
            focusIds: focusIds,
            desiredStates: states,
            templateIds: templateIds)));
    title.dispose();
  }

  Future<DesiredState?> _desiredState([DesiredState? original]) async {
    final category = TextEditingController(text: original?.category);
    final description = TextEditingController(text: original?.description);
    final value = TextEditingController(text: original?.value?.toString());
    final unit = TextEditingController(text: original?.unit);
    var comparison = original?.comparison ?? Comparison.atLeast;
    var goalId = original?.goalId;
    DesiredState? result;
    await _editor(
        heading: 'Desired state',
        fields: (update) => [
              _text(category, 'Life category'),
              _text(description, 'Desired state description'),
              _number(value, 'Quantitative target (optional)'),
              _text(unit, 'Unit'),
              DropdownButtonFormField<Comparison>(
                  value: comparison,
                  decoration: const InputDecoration(labelText: 'Comparison'),
                  items: Comparison.values
                      .map((c) =>
                          DropdownMenuItem(value: c, child: Text(c.name)))
                      .toList(),
                  onChanged: (v) => update(() => comparison = v!)),
              DropdownButtonFormField<String>(
                  value: goalId ?? '',
                  decoration: const InputDecoration(labelText: 'Linked goal'),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('None')),
                    ...goals.map((g) =>
                        DropdownMenuItem(value: g.id, child: Text(g.title)))
                  ],
                  onChanged: (v) => update(() => goalId = v == '' ? null : v)),
            ],
        save: () async {
          final number = _parse(value.text);
          if (category.text.trim().isEmpty ||
              (description.text.trim().isEmpty && number == null)) {
            throw ArgumentError('Enter a category and desired state.');
          }
          result = DesiredState(
              id: original?.id ?? newId(),
              category: category.text.trim(),
              description: description.text.trim(),
              value: number,
              unit: unit.text.trim(),
              comparison: comparison,
              goalId: goalId);
        });
    for (final c in [category, description, value, unit]) {
      c.dispose();
    }
    return result;
  }

  Future<void> _editFocus([FocusList? original]) async {
    final title = TextEditingController(text: original?.title);
    final now = DateTime.now();
    var start = original?.start ?? DateTime(now.year, now.month, now.day);
    var end = original?.end ?? DateTime(now.year, now.month, now.day + 1);
    final items = [...?original?.items];
    var kind = FocusKind.goal;
    final text = TextEditingController();
    await _editor(
        heading: original == null ? 'New Focus List' : 'Edit Focus List',
        fields: (update) => [
              _text(title, 'Title'),
              _range(
                  start,
                  end,
                  (s, e) => update(() {
                        start = s;
                        end = e;
                      })),
              if (items.isNotEmpty && end.isAfter(start))
                OutlinedButton.icon(
                    onPressed: () => _showFocusPreview(start, [
                          FocusList(
                              id: original?.id ?? 'preview',
                              title:
                                  title.text.isEmpty ? 'This list' : title.text,
                              start: start,
                              end: end,
                              items: items),
                        ]),
                    icon: const Icon(Icons.account_tree_outlined),
                    label: const Text('Preview inherited rules')),
              for (var i = 0; i < items.length; i++)
                ListTile(
                    title: Text(_focusName(items[i])),
                    subtitle: Text(items[i].kind.name),
                    leading: Switch(
                        value: items[i].include,
                        onChanged: (v) => update(() {
                              final r = items[i];
                              items[i] = FocusRule(
                                  kind: r.kind, ref: r.ref, include: v);
                            })),
                    trailing: IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Remove focus rule',
                        onPressed: () => update(() => items.removeAt(i)))),
              DropdownButtonFormField<FocusKind>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'Add rule type'),
                  items: FocusKind.values
                      .map((v) =>
                          DropdownMenuItem(value: v, child: Text(v.name)))
                      .toList(),
                  onChanged: (v) => update(() => kind = v!)),
              if ([
                FocusKind.goal,
                FocusKind.task,
                FocusKind.activity,
                FocusKind.action
              ].contains(kind))
                if (widget.organization != null)
                  OutlinedButton.icon(
                      icon: const Icon(Icons.add),
                      label: const Text('Add focus item'),
                      onPressed: () async {
                        final chosenKind = kind;
                        final objectKind =
                            OrganizationKind.values.byName(chosenKind.name);
                        final options = _focusOptions(chosenKind).where(
                            (item) => !items.any((rule) =>
                                rule.kind == chosenKind &&
                                rule.ref == item.$1));
                        final chosen = await showObjectSelector(context,
                            title: 'Add ${chosenKind.name} focus items',
                            objects: [
                              for (final option in options)
                                SelectableObject(
                                    ref: ObjectRef(objectKind, option.$1),
                                    title: option.$2)
                            ],
                            organization: organization,
                            allowedKinds: {objectKind},
                            onCreate: chosenKind == FocusKind.task
                                ? null
                                : (_) async {
                                    if (chosenKind == FocusKind.goal) {
                                      final goal = await _editGoal();
                                      if (goal == null) return null;
                                      if (mounted) await _refresh();
                                      return _selectableGoal(goal);
                                    }
                                    final item = await _editDefinition(
                                        null,
                                        chosenKind == FocusKind.activity
                                            ? WorkKind.activity
                                            : WorkKind.action);
                                    if (item == null) return null;
                                    if (mounted) await _refresh();
                                    return _selectable(item);
                                  });
                        if (chosen != null && mounted) {
                          update(() {
                            for (final ref in chosen) {
                              final rule =
                                  FocusRule(kind: chosenKind, ref: ref.id);
                              if (!items.any((i) => i.key == rule.key)) {
                                items.add(rule);
                              }
                            }
                          });
                        }
                      })
                else
                  _addChoice(
                      'Add focus item',
                      _focusOptions(kind),
                      (id) => update(() {
                            final r = FocusRule(kind: kind, ref: id);
                            if (!items.any((i) => i.key == r.key)) items.add(r);
                          }))
              else ...[
                if (kind == FocusKind.category && widget.organization != null)
                  OutlinedButton(
                      onPressed: () async {
                        final chosen = await showNamedOption(context,
                            title: 'Select focus category',
                            options: [
                              for (final c in organization.categories)
                                (c.title, organization.categoryPath(c.id))
                            ]);
                        if (chosen != null && mounted) {
                          update(() {
                            final rule = FocusRule(
                                kind: FocusKind.category, ref: chosen);
                            if (!items.any((i) => i.key == rule.key)) {
                              items.add(rule);
                            }
                          });
                        }
                      },
                      child: const Text('Select category')),
                _text(text, 'Rule content'),
                OutlinedButton(
                    onPressed: () => update(() {
                          final r =
                              FocusRule(kind: kind, ref: text.text.trim());
                          if (r.ref.isNotEmpty &&
                              !items.any((i) => i.key == r.key)) {
                            items.add(r);
                            text.clear();
                          }
                        }),
                    child: const Text('Add rule')),
              ],
            ],
        save: () => widget.store.saveFocusList(FocusList(
            id: original?.id ?? newId(),
            title: title.text.trim(),
            start: start,
            end: end,
            items: items)));
    title.dispose();
    text.dispose();
  }

  List<(String, String)> _focusOptions(FocusKind k) => switch (k) {
        FocusKind.goal => goals.map((g) => (g.id, g.title)).toList(),
        FocusKind.task => tasks.map((t) => (t.id, t.title)).toList(),
        FocusKind.activity || FocusKind.action => definitions
            .where((d) => d.kind.name == k.name)
            .map((d) => (d.id, d.title))
            .toList(),
        _ => [],
      };
  String _focusName(FocusRule r) =>
      _focusOptions(r.kind)
          .where((item) => item.$1 == r.ref)
          .map((item) => item.$2)
          .firstOrNull ??
      r.ref;
  String _focusKeyName(String key) {
    final separator = key.indexOf(':');
    if (separator < 0) return key;
    final kind = FocusKind.values.byName(key.substring(0, separator));
    return _focusName(FocusRule(kind: kind, ref: key.substring(separator + 1)));
  }

  Future<void> _showFocusPreview(DateTime at, List<FocusList> lists) async {
    final graph = GoalGraph(goals, tasks);
    final work = WorkGraph(definitions);
    final effective = resolveFocus(at, lists, graph, work);
    final explanations = <String, List<String>>{};
    for (final list in lists) {
      if (at.isBefore(list.start) || !at.isBefore(list.end)) continue;
      for (final rule in list.items) {
        final single = resolveFocus(
            at,
            [
              FocusList(
                  id: list.id,
                  title: list.title,
                  start: list.start,
                  end: list.end,
                  items: [rule]),
            ],
            graph,
            work);
        for (final key in {...single.included, ...single.excluded}) {
          final origin = _focusName(rule);
          final relation = key == rule.key
              ? 'Direct rule: $origin'
              : 'Inherited via $origin → ${_focusKeyName(key)}';
          explanations.putIfAbsent(key, () => []).add(
              '${list.title} · ${rule.include ? 'Include' : 'Exclude'} · $relation');
        }
      }
    }
    final keys = {...effective.included, ...effective.excluded}.toList()
      ..sort((a, b) => _focusKeyName(a).compareTo(_focusKeyName(b)));
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('Effective Focus List'),
              content: SizedBox(
                  width: 480,
                  child: SingleChildScrollView(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                        const Text(
                            'Explicit exclusions take precedence over inherited and direct inclusions.'),
                        if (keys.isEmpty)
                          const ListTile(
                              title: Text('No relevant rules for this date.')),
                        for (final key in keys)
                          ListTile(
                            leading: Icon(effective.excluded.contains(key)
                                ? Icons.remove_circle_outline
                                : Icons.check_circle_outline),
                            title: Text(
                                '${_focusKeyName(key)} · ${effective.excluded.contains(key) ? 'Excluded' : 'Relevant'}'),
                            subtitle: Text(explanations[key]?.join('\n') ?? ''),
                          ),
                      ]))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'))
              ],
            ));
  }

  double? _parse(String input) {
    if (input.trim().isEmpty) return null;
    final value = double.tryParse(input);
    if (value == null || !value.isFinite) {
      throw ArgumentError('Enter a valid number.');
    }
    return value;
  }

  Widget _text(TextEditingController controller, String label) => TextField(
      controller: controller, decoration: InputDecoration(labelText: label));
  Widget _number(TextEditingController controller, String label) => TextField(
      controller: controller,
      keyboardType:
          const TextInputType.numberWithOptions(decimal: true, signed: true),
      decoration: InputDecoration(labelText: label));
  Widget _choices(Iterable<(String, String)> options, List<String> selected,
          void Function(VoidCallback) update) =>
      Wrap(spacing: 8, children: [
        for (final option in options)
          FilterChip(
              label: Text(option.$2),
              selected: selected.contains(option.$1),
              onSelected: (v) => update(() {
                    if (v) {
                      selected.add(option.$1);
                    } else {
                      selected.remove(option.$1);
                    }
                  }))
      ]);
  Widget _addChoice(String label, List<(String, String)> options,
          ValueChanged<String> pick) =>
      PopupMenuButton<String>(
          enabled: options.isNotEmpty,
          onSelected: pick,
          itemBuilder: (_) => options
              .map((o) => PopupMenuItem(value: o.$1, child: Text(o.$2)))
              .toList(),
          child: ListTile(leading: const Icon(Icons.add), title: Text(label)));
  Future<DateTime?> _pickDate(DateTime initial) => showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime(2300));
  Widget _range(DateTime start, DateTime end,
          void Function(DateTime, DateTime) change) =>
      Column(children: [
        ListTile(
            title: const Text('Start date'),
            subtitle: Text(_date(start)),
            onTap: () async {
              final picked = await _pickDate(start);
              if (picked != null) change(picked, end);
            }),
        ListTile(
            title: const Text('End date (inclusive)'),
            subtitle: Text(_date(end.subtract(const Duration(days: 1)))),
            onTap: () async {
              final picked =
                  await _pickDate(end.subtract(const Duration(days: 1)));
              if (picked != null) {
                change(
                    start, DateTime(picked.year, picked.month, picked.day + 1));
              }
            }),
      ]);

  Future<void> _editor(
      {required String heading,
      required List<Widget> Function(void Function(VoidCallback)) fields,
      required Future<void> Function() save}) async {
    String? error;
    var saving = false;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        builder: (dialogContext) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
                  title: Text(heading),
                  content: SizedBox(
                      width: 500,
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
                        child: Text(saving ? 'Saving…' : 'Save'))
                  ],
                )));
    await navigator.push(route);
    await route.completed;
  }
}
