part of 'sqlite_pilot_store.dart';

Future<void> createDailySchema(DatabaseExecutor db) async {
  await db.execute(
      'CREATE TABLE IF NOT EXISTS day_plans(id TEXT PRIMARY KEY NOT NULL,payload TEXT NOT NULL)');
  await db.execute(
      'CREATE TABLE IF NOT EXISTS work_rules(id TEXT PRIMARY KEY NOT NULL,rule TEXT NOT NULL)');
}

Future<void> renameOccurrences(
    DatabaseExecutor db, String column, String id, String name) async {
  final source = column == 'taskId' ? 'tasks' : 'work_definitions';
  final rows = await db.query(source,
      columns: ['title'], where: 'id=?', whereArgs: [id]);
  if (rows.isEmpty || rows.single['title'] == name) return;
  for (final table in ['current_activities', 'logs']) {
    await db.update(table, {'title': name},
        where: '$column=? AND title=?', whereArgs: [id, rows.single['title']]);
  }
}

extension DailyStore on SQLitePilotStore {
  Future<List<DayPlan>> dayPlans() => _list(
      'day_plans',
      'id',
      (row) => DayPlan.fromRow((jsonDecode(row['payload'] as String) as Map)
          .cast<String, Object?>()));
  Future<void> saveDay(DayPlan plan,
          {DayPlan? expected, bool createOnly = false}) =>
      _write((db) =>
          persistDay(db, plan, expected: expected, createOnly: createOnly));

  /// Compare inside the same transaction as the item progress or timer write.
  Future<void> persistDay(DatabaseExecutor db, DayPlan plan,
      {DayPlan? expected, bool createOnly = false}) async {
    plan.validate();
    if (expected != null || createOnly) {
      final current = await db.query('day_plans',
          columns: ['payload'], where: 'id=?', whereArgs: [plan.id]);
      if (expected != null
          ? expected.id != plan.id ||
              current.isEmpty ||
              jsonEncode(expected.toRow()) != current.single['payload']
          : current.isNotEmpty) {
        throw StateError('This plan changed. Reopen it before saving.');
      }
    }
    final refs = {
      for (final b in plan.blocks)
        for (final item in b.items)
          if (item.selected != null) item.selected!
    };
    if (refs.isNotEmpty) {
      final known = {
        for (final row in await db.rawQuery(
            'SELECT id FROM tasks UNION SELECT id FROM work_definitions'))
          row['id']
      };
      if (!known.containsAll(refs)) {
        throw StateError(
            'A planned item is missing. Review the block before saving.');
      }
    }
    await _upsert(
        db, 'day_plans', {'id': plan.id, 'payload': jsonEncode(plan.toRow())});
  }

  Future<WorkIndex> workIndex() async => WorkIndex(
          await tasks(), await planning.definitions(), await planning.goals(), {
        for (final r in await _db.query('work_rules'))
          r['id'] as String: WorkRule.values.byName(r['rule'] as String)
      });

  Future<void> saveShared(
      String id, String name, String kind, WorkRule rule) async {
    _title(name);
    if (id.trim().isEmpty) throw ArgumentError('Choose an object first.');
    await _write((db) async {
      final existing =
          await db.query('work_definitions', where: 'id=?', whereArgs: [id]);
      final original = existing.isEmpty
          ? null
          : WorkDefinition.fromRow(
              (jsonDecode(existing.single['payload'] as String) as Map)
                  .cast<String, Object?>());
      final isTask =
          (await db.query('tasks', where: 'id=?', whereArgs: [id])).isNotEmpty;
      if (isTask && (kind != 'task' || original != null)) {
        throw StateError('This object has already been defined as a task.');
      }
      if (original != null &&
          original.kind != WorkKind.undefined &&
          original.kind.name != kind) {
        throw StateError(
            'Only undefined objects can be assigned a new type here.');
      }
      await renameOccurrences(db, isTask ? 'taskId' : 'definitionId', id, name);
      if (kind == 'task') {
        if (isTask) {
          await db.update('tasks', {'title': name},
              where: 'id=?', whereArgs: [id]);
        } else {
          await db.insert(
              'tasks',
              _taskRow(PilotTask(
                  id: id,
                  title: name,
                  description: original?.description ?? '')));
          for (final table in ['logs', 'current_activities']) {
            await db.update(table, {'taskId': id, 'definitionId': null},
                where: 'definitionId=?', whereArgs: [id]);
          }
          await db.delete('work_definitions', where: 'id=?', whereArgs: [id]);
        }
      } else {
        final type = WorkKind.values.byName(kind);
        final item = WorkDefinition.fromRow({
          ...?original?.toRow(),
          'id': id,
          'title': name,
          'kind': kind,
          if (original == null)
            ...WorkDefinition(id: id, title: name, kind: type).toRow(),
          if (type == WorkKind.activity &&
              (original?.components.isEmpty ?? true))
            'standalone': true
        });
        final others =
            await db.query('work_definitions', where: 'id<>?', whereArgs: [id]);
        WorkGraph([
          item,
          for (final row in others)
            WorkDefinition.fromRow((jsonDecode(row['payload'] as String) as Map)
                .cast<String, Object?>())
        ]).validate();
        await _upsert(db, 'work_definitions',
            {'id': id, 'title': name, 'payload': jsonEncode(item.toRow())});
      }
      if (original?.kind == WorkKind.undefined && kind != 'undefined') {
        // Undefined objects used the activity slot in the existing organization picker.
        if (kind != 'activity') {
          final target = kind;
          await db.execute('PRAGMA defer_foreign_keys = ON');
          for (final table in [
            'organization_assignments',
            'organization_object_tags'
          ]) {
            await db.update(table, {'kind': target},
                where: 'objectId=? AND kind=?', whereArgs: [id, 'activity']);
          }
        }
        for (final r in await db.query('focus_lists')) {
          final row = (jsonDecode(r['payload'] as String) as Map)
              .cast<String, Object?>();
          bool changed = false;
          for (final entry in row['items'] as List) {
            if (entry['ref'] == id && entry['kind'] == 'activity') {
              entry['kind'] = kind;
              changed = true;
            }
          }
          if (changed) {
            await db.update('focus_lists', {'payload': jsonEncode(row)},
                where: 'id=?', whereArgs: [r['id']]);
          }
        }
      }
      await _upsert(db, 'work_rules', {'id': id, 'rule': rule.name});
    });
    planning.notifyChange();
    _logUpdates.add(null);
  }
}
