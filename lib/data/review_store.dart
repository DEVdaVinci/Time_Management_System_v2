import 'dart:async';
import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/pilot_store.dart';
import '../domain/review.dart';
import 'planning_store.dart';
import 'organization_store.dart';

class ReviewStore {
  ReviewStore.on(this._db);
  final Database _db;
  final _updates = StreamController<void>.broadcast();
  Stream<void> get changes => _updates.stream;
  Future<void> close() => _updates.close();

  static Future<void> createSchema(DatabaseExecutor db) async {
    await db.execute(
        'CREATE TABLE IF NOT EXISTS review_settings (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)');
    await db.execute('CREATE TABLE IF NOT EXISTS log_assessments ('
        'logId TEXT NOT NULL REFERENCES logs(id), fingerprint TEXT NOT NULL, '
        'payload TEXT NOT NULL, PRIMARY KEY(logId,fingerprint))');
    await db.execute(
        'CREATE TABLE IF NOT EXISTS state_samples (id TEXT PRIMARY KEY, at INTEGER NOT NULL, payload TEXT NOT NULL)');
  }

  Row _decode(Object? payload) =>
      (jsonDecode(payload as String) as Map).cast<String, Object?>();
  Future<ReviewSettings> settings() async {
    final rows = await _db.query('review_settings', where: 'id = 1');
    return rows.isEmpty
        ? const ReviewSettings()
        : ReviewSettings.fromRow(_decode(rows.single['payload']));
  }

  Future<void> saveSettings(ReviewSettings value) async {
    await _db.insert(
        'review_settings', {'id': 1, 'payload': jsonEncode(value.toRow())},
        conflictAlgorithm: ConflictAlgorithm.replace);
    _updates.add(null);
  }

  Future<List<StateSample>> samples() async =>
      (await _db.query('state_samples', orderBy: 'at DESC'))
          .map((r) => StateSample.fromRow(_decode(r['payload'])))
          .toList();
  Future<void> saveSample(StateSample sample) async {
    for (final v in [sample.physical, sample.mental, sample.stress]) {
      if (v != null && (v < 0 || v > 10)) {
        throw ArgumentError('Ratings must be between 0 and 10.');
      }
    }
    await _db.insert(
        'state_samples',
        {
          'id': sample.id,
          'at': stamp(sample.at),
          'payload': jsonEncode(sample.toRow())
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
    _updates.add(null);
  }

  /// A shared rename or promotion preserves the identity of each occurrence.
  /// Rekey only the active revision, leaving prior corrections independent.
  /// The caller owns the shared edit transaction.
  static Future<void> updateSharedOccurrences(DatabaseExecutor db, Row fields,
      {required String where, required List<Object?> whereArgs}) async {
    final reviewed = await db.rawQuery(
        'SELECT l.*,a.fingerprint AS revision,a.payload AS assessment '
        'FROM logs l JOIN log_assessments a ON a.logId=l.id '
        'WHERE $where',
        whereArgs);
    final batch = db.batch();
    for (final row in reviewed) {
      final before = PilotLog.fromRow(row);
      if (row['revision'] != jsonEncode(before.toRow())) continue;
      final after = PilotLog.fromRow({...row, ...fields});
      final revision = jsonEncode(after.toRow());
      if (revision == row['revision']) continue;
      final payload = (jsonDecode(row['assessment'] as String) as Map)
          .cast<String, Object?>()
        ..['fingerprint'] = revision;
      batch.delete('log_assessments',
          where: 'logId=? AND fingerprint=?',
          whereArgs: [before.id, row['revision']]);
      batch.insert(
          'log_assessments',
          {
            'logId': before.id,
            'fingerprint': revision,
            'payload': jsonEncode(payload)
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    if (reviewed.isNotEmpty) await batch.commit(noResult: true);
    for (final table in ['logs', 'current_activities']) {
      await db.update(table, fields, where: where, whereArgs: whereArgs);
    }
  }

  /// Fingerprint contains the record itself, preserving assessments across later plan edits.
  /// A genuine log correction gets a new assessment and can be reviewed independently.
  Future<List<LogAssessment>> refreshAssessments(
      PilotStore pilot, PlanningStore planning,
      {Set<String>? logIds}) async {
    if (logIds?.isEmpty == true) return [];
    final List<PilotLog> logs;
    if (logIds != null && pilot is LogIdentityQuery) {
      logs = await (pilot as LogIdentityQuery).logsByIds(logIds);
    } else {
      final all = await pilot.logs();
      logs = logIds == null
          ? all
          : all.where((log) => logIds.contains(log.id)).toList();
    }
    if (logs.isEmpty) return [];
    final blocks = await pilot.blocks(), tasks = await pilot.tasks();
    final goals = await planning.goals(),
        definitions = await planning.definitions(),
        focusLists = await planning.focusLists();
    final organization = blocks.any(
            (b) => b.id.startsWith('plan:') && b.allowedCategories.isNotEmpty)
        ? await OrganizationStore.on(_db).snapshot()
        : null;
    final config = await settings();
    final result = <LogAssessment>[];
    await _db.transaction((txn) async {
      final List<Row> existingRows;
      if (logIds == null) {
        existingRows = await txn.query('log_assessments');
      } else {
        existingRows = [];
        final keys = logs.map((log) => log.id).toList();
        for (var i = 0; i < keys.length; i += 500) {
          final chunk = keys.skip(i).take(500).toList();
          final placeholders = List.filled(chunk.length, '?').join(',');
          existingRows.addAll(await txn.query('log_assessments',
              where: 'logId IN ($placeholders)', whereArgs: chunk));
        }
      }
      final existing = {
        for (final row in existingRows)
          (row['logId'], row['fingerprint']): row['payload'],
      };
      final additions = txn.batch();
      for (final log in logs) {
        final revision = jsonEncode(log.toRow());
        final payload = existing[(log.id, revision)];
        if (payload != null) {
          result.add(LogAssessment.fromRow(_decode(payload)));
          continue;
        }
        final review = LogAssessment(
            logId: log.id,
            fingerprint: revision,
            createdAt: DateTime.now(),
            segments: assessLog(log,
                blocks: blocks,
                tasks: tasks,
                goals: goals,
                definitions: definitions,
                focusLists: focusLists,
                organization: organization,
                settings: config));
        additions.insert('log_assessments', {
          'logId': log.id,
          'fingerprint': revision,
          'payload': jsonEncode(review.toRow())
        });
        result.add(review);
      }
      await additions.commit(noResult: true);
    });
    return result;
  }

  Future<List<LogAssessment>> pending(PilotStore pilot, PlanningStore planning,
          {Set<String>? logIds}) async =>
      (await refreshAssessments(pilot, planning, logIds: logIds))
          .where((a) => a.needsReview)
          .toList();

  Future<void> markReviewed(LogAssessment old,
      {Adherence? override,
      bool clearOverride = false,
      String reason = '',
      Map<String, Contribution>? goalOverrides}) async {
    final updated = LogAssessment(
        logId: old.logId,
        fingerprint: old.fingerprint,
        createdAt: old.createdAt,
        segments: old.segments,
        reviewed: true,
        override: clearOverride ? null : override ?? old.override,
        reason: reason,
        goalOverrides: goalOverrides ?? old.goalOverrides);
    final count = await _db.update(
        'log_assessments', {'payload': jsonEncode(updated.toRow())},
        where: 'logId = ? AND fingerprint = ?',
        whereArgs: [old.logId, old.fingerprint]);
    if (count != 1) throw StateError('Assessment no longer exists.');
    _updates.add(null);
  }
}
