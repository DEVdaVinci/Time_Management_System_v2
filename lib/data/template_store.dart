import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/pilot_store.dart';
import '../domain/templates.dart';

class TemplateStore {
  TemplateStore.on(this._db, {this.onChanged});
  final Database _db;
  final void Function()? onChanged;

  static Future<void> createSchema(DatabaseExecutor db) async {
    for (final table in ['routine_templates', 'repeat_rules']) {
      await db.execute(
          'CREATE TABLE IF NOT EXISTS $table(id TEXT PRIMARY KEY,payload TEXT NOT NULL)');
    }
    await db.execute(
        'CREATE TABLE IF NOT EXISTS schedule_instances(id TEXT PRIMARY KEY, skipped INTEGER NOT NULL DEFAULT 0)');
  }

  Future<List<T>> _read<T>(String table, T Function(Row) decoder) async =>
      (await _db.query(table, orderBy: 'id'))
          .map((row) => decoder((jsonDecode(row['payload'] as String) as Map)
              .cast<String, Object?>()))
          .toList();
  Future<List<RoutineTemplate>> templates() =>
      _read('routine_templates', RoutineTemplate.fromRow);
  Future<List<RepeatRule>> rules() => _read('repeat_rules', RepeatRule.fromRow);
  Future<void> _save(String table, Row row) async {
    await _db.insert(table, {'id': row['id'], 'payload': jsonEncode(row)},
        conflictAlgorithm: ConflictAlgorithm.replace);
    onChanged?.call();
  }

  Future<void> saveTemplate(RoutineTemplate template) =>
      _save('routine_templates', template.toRow());
  Future<void> saveRule(RepeatRule rule) async {
    rule.expand(rule.startDay, rule.startDay);
    await _save('repeat_rules', rule.toRow());
  }

  Future<void> _insertNew(DatabaseExecutor db, PilotBlock block) async {
    if ((await db
            .query('schedule_instances', where: 'id=?', whereArgs: [block.id]))
        .isNotEmpty) return;
    if ((await db.query('blocks', where: 'id=?', whereArgs: [block.id]))
        .isEmpty) {
      await db.insert('blocks', block.toRow());
    }
    await db.insert('schedule_instances', {'id': block.id, 'skipped': 0});
  }

  Future<void> apply(TemplatePreview preview) async {
    if (!preview.fits)
      throw StateError('Reduce selected time or increase template capacity.');
    await _db.transaction((db) async {
      for (final block in preview.blocks) {
        await _insertNew(db, block);
      }
    });
    onChanged?.call();
  }

  Future<void> materializeRecurrences(DateTime from, DateTime through) async {
    final recurrence = await rules();
    await _db.transaction((db) async {
      for (final rule in recurrence) {
        for (final block in rule.expand(from, through)) {
          await _insertNew(db, block);
        }
      }
    });
    onChanged?.call();
  }

  Future<void> skipOccurrence(String blockId) async {
    await _db.transaction((db) async {
      await db.delete('blocks', where: 'id=?', whereArgs: [blockId]);
      await db.insert('schedule_instances', {'id': blockId, 'skipped': 1},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
    onChanged?.call();
  }
}
