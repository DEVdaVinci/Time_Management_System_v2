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
  // A custom title can match a later definition name by coincidence.
  await ReviewStore.updateSharedOccurrences(db, {'title': name},
      where: '$column=? AND title=? AND COALESCE(customTitle,0)=0',
      whereArgs: [id, rows.single['title']]);
}

extension DailyStore on SQLitePilotStore {
  Future<List<DayPlan>> dayPlans() => readDayPlans(_db);
  Future<List<DayPlan>> readDayPlans(DatabaseExecutor db,
      {bool scheduledOnly = false}) async {
    final records = await db.query('day_plans', orderBy: 'id');
    final plans = <DayPlan>[];
    for (final row in records) {
      final payload =
          (jsonDecode(row['payload'] as String) as Map).cast<String, Object?>();
      if (!scheduledOnly || payload['date'] != null) {
        plans.add(DayPlan.fromRow(payload));
      }
    }
    return plans;
  }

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
      final previous = current.isEmpty
          ? null
          : DayPlan.fromRow(
              (jsonDecode(current.single['payload'] as String) as Map)
                  .cast<String, Object?>());
      if ((createOnly && previous != null) ||
          (expected != null &&
              (previous == null ||
                  expected.id != plan.id ||
                  jsonEncode(expected.toRow()) !=
                      jsonEncode(previous.toRow())))) {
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

  Future<WorkIndex> workIndex(
          {List<PilotTask>? tasks, List<WorkDefinition>? definitions}) async =>
      WorkIndex(tasks ?? await this.tasks(),
          definitions ?? await planning.definitions(), await planning.goals(), {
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
                  description: original?.description ?? '',
                  archived: original?.archived ?? false)));
          await ReviewStore.updateSharedOccurrences(
              db, {'taskId': id, 'definitionId': null},
              where: 'definitionId=?', whereArgs: [id]);
          await db.delete('work_definitions', where: 'id=?', whereArgs: [id]);
        }
      } else {
        final type = WorkKind.values.byName(kind);
        final source =
            original ?? WorkDefinition(id: id, title: name, kind: type);
        final item = WorkDefinition.fromRow({
          ...source.toRow(),
          'title': name,
          'kind': kind,
          if (type == WorkKind.activity && source.components.isEmpty)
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
      await PlanningStore.promoteLinks(db, original, kind);
      await _upsert(db, 'work_rules', {'id': id, 'rule': rule.name});
    });
    planning.notifyChange();
    _logUpdates.add(null);
  }
}
