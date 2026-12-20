import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/alarm_settings.dart';
import '../domain/pilot_store.dart';

class AlarmSettingsStore {
  AlarmSettingsStore.on(this._db, {this.onChanged});
  final Database _db;
  final void Function()? onChanged;
  static Future<void> createSchema(DatabaseExecutor db) async {
    for (final table in [
      'alarm_rules',
      'checkin_settings',
      'configurable_checkins'
    ]) {
      await db.execute(
          'CREATE TABLE IF NOT EXISTS $table(id TEXT PRIMARY KEY,payload TEXT NOT NULL)');
    }
  }

  Future<void> saveRule(AlarmRule rule) async {
    rule.validate();
    await _db.insert(
        'alarm_rules', {'id': rule.id, 'payload': jsonEncode(rule.toRow())},
        conflictAlgorithm: ConflictAlgorithm.replace);
    onChanged?.call();
  }

  Future<List<AlarmRule>> rules() async =>
      (await _db.query('alarm_rules', orderBy: 'id'))
          .map((row) => AlarmRule.fromRow(
              (jsonDecode(row['payload'] as String) as Map)
                  .cast<String, Object?>()))
          .toList();
  Future<List<CheckInQuestion>> questions() async {
    final rows = await _db
        .query('checkin_settings', where: 'id=?', whereArgs: ['questions']);
    if (rows.isEmpty) return [...defaultQuestions];
    return (jsonDecode(rows.single['payload'] as String) as List)
        .map((row) =>
            CheckInQuestion.fromRow((row as Map).cast<String, Object?>()))
        .toList();
  }

  Future<void> saveQuestions(List<CheckInQuestion> questions) async {
    if (questions.map((q) => q.id).toSet().length != questions.length ||
        questions.any((q) => q.prompt.trim().isEmpty))
      throw ArgumentError('Invalid check-in questions');
    await _db.insert(
        'checkin_settings',
        {
          'id': 'questions',
          'payload': jsonEncode(questions.map((q) => q.toRow()).toList())
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
    onChanged?.call();
  }

  Future<ConfigurableCheckIn?> pending() async {
    final rows = await _db.query('configurable_checkins');
    final drafts = rows
        .map((row) => ConfigurableCheckIn.fromRow(
            (jsonDecode(row['payload'] as String) as Map)
                .cast<String, Object?>()))
        .where((item) => !item.submitted)
        .toList()
      ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return drafts.isEmpty ? null : drafts.first;
  }

  Future<void> saveDraft(ConfigurableCheckIn draft) async {
    await _db.insert('configurable_checkins',
        {'id': draft.id, 'payload': jsonEncode(draft.toRow())},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> discardDraft(String id) async {
    await _db.delete('configurable_checkins', where: 'id=?', whereArgs: [id]);
  }

  Future<void> submit(ConfigurableCheckIn draft) async {
    final pilot = draft.toPilot();
    final submitted = ConfigurableCheckIn(
        id: draft.id,
        startedAt: draft.startedAt,
        answers: draft.answers,
        questions: draft.questions,
        submitted: true);
    await _db.transaction((tx) async {
      await tx.insert('configurable_checkins',
          {'id': draft.id, 'payload': jsonEncode(submitted.toRow())},
          conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.insert('checkins', pilot.toRow(),
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
    onChanged?.call();
  }
}
