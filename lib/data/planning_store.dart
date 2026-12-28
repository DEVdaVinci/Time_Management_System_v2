import 'dart:async';
import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/pilot_store.dart';
import '../domain/planning.dart';
import 'organization_store.dart';

/// Shares the pilot database. The caller owns opening, upgrades and closing.
class PlanningStore {
  PlanningStore.on(this._db, {this.onRename});
  final Future<void> Function(DatabaseExecutor, String, String, String)?
      onRename;
  final Database _db;
  final _updates = StreamController<void>.broadcast();
  Stream<void> get changes => _updates.stream;
  void notifyChange() => _updates.add(null);
  Future<void> close() => _updates.close();

  static Future<void> createSchema(DatabaseExecutor db) async {
    for (final table in [
      'work_definitions',
      'goals',
      'life_periods',
      'focus_lists'
    ]) {
      await db.execute('CREATE TABLE IF NOT EXISTS $table ('
          'id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, payload TEXT NOT NULL)');
    }
    await db.execute('CREATE TABLE IF NOT EXISTS goal_tasks ('
        'goalId TEXT NOT NULL REFERENCES goals(id), taskId TEXT NOT NULL REFERENCES tasks(id),'
        'PRIMARY KEY(goalId,taskId))');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS goal_tasks_task ON goal_tasks(taskId)');
  }

  Future<List<T>> _list<T>(
      DatabaseExecutor db, String table, T Function(Row) read) async {
    final records = await db.query(table, orderBy: 'title COLLATE NOCASE, id');
    return records
        .map((r) => read((jsonDecode(r['payload'] as String) as Map)
            .cast<String, Object?>()))
        .toList();
  }

  Future<void> _save(DatabaseExecutor db, String table, Row row) async {
    final payload = {
      'id': row['id'],
      'title': row['title'],
      'payload': jsonEncode(row)
    };
    final updated = await db
        .update(table, payload, where: 'id = ?', whereArgs: [row['id']]);
    if (updated == 0) await db.insert(table, payload);
  }

  Future<void> _write(Future<void> Function(Transaction) action) async {
    await _db.transaction(action);
    _updates.add(null);
  }

  Future<List<PilotTask>> _tasks(DatabaseExecutor db) async {
    return (await db.query('tasks'))
        .map((r) => PilotTask(
              id: r['id'] as String,
              title: r['title'] as String,
              completed: flag(r['completed']),
              category: r['category'] as String,
              steps: rows(jsonDecode(r['steps'] as String))
                  .map(PilotStep.fromRow)
                  .toList(),
              actionCompletion: flag(r['actionCompletion']),
            ))
        .toList();
  }

  Future<List<WorkDefinition>> definitions() =>
      _list(_db, 'work_definitions', WorkDefinition.fromRow);
  Future<List<Goal>> goals() => _list(_db, 'goals', Goal.fromRow);
  Future<List<LifePeriod>> periods() =>
      _list(_db, 'life_periods', LifePeriod.fromRow);
  Future<List<FocusList>> focusLists() =>
      _list(_db, 'focus_lists', FocusList.fromRow);

  /// An undefined object can become an activity, action or task through the
  /// shared editor, or an activity/action through the planning editor.
  static Future<void> promoteLinks(
      DatabaseExecutor db, WorkDefinition? original, String kind) async {
    if (original?.kind != WorkKind.undefined ||
        kind == 'undefined' ||
        kind == 'activity') return;
    final id = original!.id;
    await OrganizationStore.promoteAssignment(
        db, id, OrganizationKind.values.byName(kind));
    for (final record in await db.query('focus_lists')) {
      final list = FocusList.fromRow(
          (jsonDecode(record['payload'] as String) as Map)
              .cast<String, Object?>());
      if (!list.items
          .any((rule) => rule.kind == FocusKind.activity && rule.ref == id)) {
        continue;
      }
      final updated = FocusList(
          id: list.id,
          title: list.title,
          start: list.start,
          end: list.end,
          items: [
            for (final rule in list.items)
              if (rule.kind == FocusKind.activity && rule.ref == id)
                FocusRule(
                    kind: FocusKind.values.byName(kind),
                    ref: id,
                    include: rule.include)
              else
                rule
          ]);
      await db.update('focus_lists', {'payload': jsonEncode(updated.toRow())},
          where: 'id=?', whereArgs: [list.id]);
    }
  }

  Future<void> saveDefinition(WorkDefinition item) => _write((db) async {
        final others =
            await _list(db, 'work_definitions', WorkDefinition.fromRow);
        final prior = others.where((d) => d.id == item.id).firstOrNull;
        if (prior == null &&
            (await db.query('tasks',
                    columns: ['id'], where: 'id=?', whereArgs: [item.id]))
                .isNotEmpty) {
          throw StateError('This object is already a task. Reopen it to edit.');
        }
        WorkGraph([...others.where((x) => x.id != item.id), item]).validate();
        await onRename?.call(db, 'definitionId', item.id, item.title);
        await _save(db, 'work_definitions', item.toRow());
        await promoteLinks(db, prior, item.kind.name);
      });

  Future<void> saveGoal(Goal item) => _write((db) async {
        final others = await _list(db, 'goals', Goal.fromRow);
        GoalGraph([...others.where((x) => x.id != item.id), item],
                await _tasks(db))
            .validate();
        await _save(db, 'goals', item.toRow());
        await db
            .delete('goal_tasks', where: 'goalId = ?', whereArgs: [item.id]);
        for (final taskId in item.taskIds.toSet()) {
          await db.insert('goal_tasks', {'goalId': item.id, 'taskId': taskId});
        }
      });

  Future<void> savePeriod(LifePeriod period) => _write((db) async {
        final others = await _list(db, 'life_periods', LifePeriod.fromRow);
        final periods = {for (final p in others) p.id: p, period.id: period};
        final goals =
            (await _list(db, 'goals', Goal.fromRow)).map((g) => g.id).toSet();
        final focuses = (await _list(db, 'focus_lists', FocusList.fromRow))
            .map((f) => f.id)
            .toSet();
        final templates = periods.values.any((p) => p.templateIds.isNotEmpty)
            ? (await db.query('routine_templates', columns: ['id']))
                .map((row) => row['id'] as String)
                .toSet()
            : <String>{};
        for (final item in periods.values) {
          if (item.title.trim().isEmpty || !item.end.isAfter(item.start)) {
            throw ArgumentError('Enter a title and positive period.');
          }
          if (item.goalIds.any((id) => !goals.contains(id)) ||
              item.focusIds.any((id) => !focuses.contains(id)) ||
              item.templateIds.any((id) => !templates.contains(id))) {
            throw ArgumentError('Unknown period link.');
          }
          final visited = {item.id};
          var parentId = item.parentId;
          var child = item;
          while (parentId != null) {
            final parent = periods[parentId];
            if (parent == null ||
                !visited.add(parentId) ||
                child.start.isBefore(parent.start) ||
                child.end.isAfter(parent.end)) {
              throw ArgumentError('Invalid period nesting.');
            }
            child = parent;
            parentId = parent.parentId;
          }
          for (final state in item.desiredStates) {
            if (state.category.trim().isEmpty ||
                (state.description.trim().isEmpty && state.value == null) ||
                state.value?.isFinite == false ||
                (state.goalId != null && !goals.contains(state.goalId))) {
              throw ArgumentError('Invalid desired state.');
            }
          }
        }
        await _save(db, 'life_periods', period.toRow());
      });

  Future<void> saveFocusList(FocusList item) => _write((db) async {
        if (!item.end.isAfter(item.start) || item.title.trim().isEmpty) {
          throw ArgumentError('Enter a title and positive date range.');
        }
        final goals =
            (await _list(db, 'goals', Goal.fromRow)).map((g) => g.id).toSet();
        final tasks = (await _tasks(db)).map((t) => t.id).toSet();
        final definitions = {
          for (final d
              in await _list(db, 'work_definitions', WorkDefinition.fromRow))
            d.id: d
        };
        final keys = <String>{};
        for (final rule in item.items) {
          if (!keys.add(rule.key) || rule.ref.trim().isEmpty) {
            throw ArgumentError('Focus rules must have distinct entries.');
          }
          final known = switch (rule.kind) {
            FocusKind.goal => goals.contains(rule.ref),
            FocusKind.task => tasks.contains(rule.ref),
            FocusKind.action => definitions[rule.ref]?.kind == WorkKind.action,
            FocusKind.activity =>
              definitions[rule.ref]?.kind == WorkKind.activity ||
                  definitions[rule.ref]?.kind == WorkKind.undefined,
            _ => true,
          };
          if (!known) throw ArgumentError('Unknown focus item.');
        }
        await _save(db, 'focus_lists', item.toRow());
      });
}
