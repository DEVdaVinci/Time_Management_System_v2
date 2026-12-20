import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/calendar_time.dart';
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
    if (rule.zoneId != null) dateInZone(rule.zoneId!, DateTime.now());
    rule.expand(rule.startDay, rule.startDay);
    await _db.transaction((db) async {
      final priorRows =
          await db.query('repeat_rules', where: 'id=?', whereArgs: [rule.id]);
      if (priorRows.isNotEmpty) {
        final previous = RepeatRule.fromRow(
            (jsonDecode(priorRows.single['payload'] as String) as Map)
                .cast<String, Object?>());
        await _reviseOccurrences(db, previous, rule, DateTime.now());
      }
      await db.insert(
          'repeat_rules', {'id': rule.id, 'payload': jsonEncode(rule.toRow())},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
    onChanged?.call();
  }

  bool _matches(PilotBlock previous, Row row) {
    final expected = previous.toRow();
    return expected.entries.every((entry) => row[entry.key] == entry.value);
  }

  /// schedule_instances values: 0 generated, 1 skipped, 2 user override.
  /// Older rows without explicit override markers are compared to their previous
  /// rule before edits. Only unmodified future blocks are replaced or removed.
  Future<void> _reviseOccurrences(DatabaseExecutor db, RepeatRule previous,
      RepeatRule next, DateTime now) async {
    final prefix = 'recurrence:${previous.id}:';
    final records = await db.query('schedule_instances',
        where: 'substr(id, 1, ?) = ?', whereArgs: [prefix.length, prefix]);
    DateTime? through;
    for (final record in records) {
      final id = record['id'] as String;
      final date =
          DateTime.tryParse('${id.substring(prefix.length)}T00:00:00Z');
      final previousToday = previous.zoneId == null
          ? civilDay(now)
          : dateInZone(previous.zoneId!, now);
      final nextToday =
          next.zoneId == null ? civilDay(now) : dateInZone(next.zoneId!, now);
      final firstToday =
          previousToday.isBefore(nextToday) ? previousToday : nextToday;
      if (date == null || date.isBefore(firstToday)) continue;
      if (through == null || date.isAfter(through)) through = date;
      if (record['skipped'] != 0) continue;
      final rows = await db.query('blocks', where: 'id=?', whereArgs: [id]);
      if (rows.isEmpty) {
        // Preserve a previously deleted occurrence rather than re-creating it.
        await db.update('schedule_instances', {'skipped': 1},
            where: 'id=?', whereArgs: [id]);
        continue;
      }
      final oldBlocks = previous.expandWithIssues(date, date).blocks;
      final current = PilotBlock.fromRow(rows.single);
      if (oldBlocks.isEmpty || !_matches(oldBlocks.single, rows.single)) {
        await db.update('schedule_instances', {'skipped': 2},
            where: 'id=?', whereArgs: [id]);
        continue;
      }
      if (!current.start.isAfter(now)) continue;
      final replacement = next.expand(date, date);
      if (replacement.isEmpty) {
        await db.delete('blocks', where: 'id=?', whereArgs: [id]);
        await db.delete('schedule_instances', where: 'id=?', whereArgs: [id]);
      } else {
        await db.update('blocks', replacement.single.toRow(),
            where: 'id=?', whereArgs: [id]);
      }
    }
    // If weekdays changed, create newly applicable dates within the future
    // materialization horizon. Skips and manual edits block duplicate inserts.
    if (through != null) {
      final first =
          next.zoneId == null ? civilDay(now) : dateInZone(next.zoneId!, now);
      for (final block in next.expand(first, through)) {
        if (block.start.isAfter(now)) await _insertNew(db, block);
      }
    }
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
    if (!preview.fits) {
      throw StateError('Reduce selected time or increase template capacity.');
    }
    await _db.transaction((db) async {
      for (final block in preview.blocks) {
        await _insertNew(db, block);
      }
    });
    onChanged?.call();
  }

  Future<List<WallTimeException>> materializeRecurrences(
      DateTime from, DateTime through) async {
    final issues = <WallTimeException>[];
    await _db.transaction((db) async {
      final recurrence = (await db.query('repeat_rules')).map((row) =>
          RepeatRule.fromRow((jsonDecode(row['payload'] as String) as Map)
              .cast<String, Object?>()));
      for (final rule in recurrence) {
        final expansion = rule.expandWithIssues(from, through);
        issues.addAll(expansion.issues);
        for (final block in expansion.blocks) {
          await _insertNew(db, block);
        }
      }
    });
    onChanged?.call();
    return List.unmodifiable(issues);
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
