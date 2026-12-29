import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../domain/alarm_settings.dart';
import '../domain/calendar_time.dart';
import '../domain/pilot_store.dart';
import '../domain/planning.dart';
import '../domain/day_plan.dart';
import '../domain/review.dart';
import '../domain/templates.dart';
import '../domain/tracking.dart';
import 'appearance_store.dart';
import 'tracking_store.dart';
import 'organization_store.dart';

class BackupSummary {
  BackupSummary(this.createdAt, this.schemaVersion, Map<String, int> tables)
      : tables = Map.unmodifiable(tables);
  final DateTime createdAt;
  final int schemaVersion;
  final Map<String, int> tables;
  int get recordCount => tables.values.fold(0, (sum, count) => sum + count);
}

class BackupRefreshException implements Exception {
  const BackupRefreshException();
}

/// Logical backup of one complete application database.
class BackupStore {
  BackupStore.on(this._db, {this.onRestored});
  final Database _db;
  final void Function()? onRestored;

  static const maxBytes = 32 * 1024 * 1024;
  static const _format = 'tms.sqlite.logical';

  Future<String> exportJson() => _db.transaction((tx) async {
        final schema = await _schema(tx);
        await _checkIntegrity(tx);
        final tables = <String, List<Row>>{};
        for (final name in schema.keys) {
          tables[name] = await tx.query(name);
        }
        final text = jsonEncode({
          'format': _format,
          'formatVersion': 1,
          'schemaVersion': await _version(tx),
          'createdAt': DateTime.now().toUtc().toIso8601String(),
          'tables': tables,
        });
        _checkSize(text);
        return text;
      });

  /// Validates the selected document without changing the database.
  Future<BackupSummary> inspect(String text) {
    final backup = _decode(text);
    return _db.transaction((tx) async {
      await _validate(tx, backup);
      return backup.summary;
    });
  }

  /// Replaces all app records atomically. Call only after explicit confirmation.
  Future<void> restoreJson(String text) async {
    final backup = _decode(text);
    await _db.transaction((tx) async {
      final schema = await _validate(tx, backup);
      final orders = await _dependencyOrder(tx, schema.keys);
      for (final name in orders.reversed) {
        await tx.delete(name);
      }
      for (final name in orders) {
        for (final row in backup.tables[name]!) {
          await tx.insert(name, row,
              conflictAlgorithm: ConflictAlgorithm.abort);
        }
      }
      if (schema.containsKey('organization_categories')) {
        if (backup.version < 8) await OrganizationStore.migrateLegacyTasks(tx);
        await OrganizationStore.validateSnapshot(tx);
      }
      await _checkIntegrity(tx);
    });
    try {
      onRestored?.call();
    } catch (_) {
      throw const BackupRefreshException();
    }
  }

  void _checkSize(String text) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw const FormatException('Backup exceeds the 32 MiB limit.');
    }
  }

  _Backup _decode(String text) {
    _checkSize(text);
    final decoded = jsonDecode(text);
    if (decoded is! Map ||
        decoded['format'] != _format ||
        decoded['formatVersion'] != 1 ||
        decoded['schemaVersion'] is! int ||
        decoded['createdAt'] is! String ||
        decoded['tables'] is! Map) {
      throw const FormatException('Unsupported Time Management backup.');
    }
    final date = DateTime.tryParse(decoded['createdAt'] as String);
    if (date == null) {
      throw const FormatException('Invalid backup creation date.');
    }
    final tables = <String, List<Row>>{};
    for (final entry in (decoded['tables'] as Map).entries) {
      if (entry.key is! String || entry.value is! List) {
        throw const FormatException('Invalid backup table.');
      }
      final rows = <Row>[];
      for (final row in entry.value as List) {
        if (row is! Map || row.keys.any((key) => key is! String)) {
          throw const FormatException('Invalid backup record.');
        }
        rows.add(row.cast<String, Object?>());
      }
      tables[entry.key as String] = rows;
    }
    return _Backup(date, decoded['schemaVersion'] as int, tables);
  }

  Future<int> _version(DatabaseExecutor tx) async =>
      (await tx.rawQuery('PRAGMA user_version')).single.values.single as int;

  Future<Map<String, List<Row>>> _schema(DatabaseExecutor tx) async {
    final records = await tx.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name");
    final result = <String, List<Row>>{};
    for (final record in records) {
      final name = record['name'] as String;
      if (name.startsWith('sqlite_') || name == 'android_metadata') continue;
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
        throw StateError('Unsupported database table name.');
      }
      result[name] = await tx.rawQuery('PRAGMA table_info("$name")');
    }
    return result;
  }

  Future<Map<String, List<Row>>> _validate(
      DatabaseExecutor tx, _Backup backup) async {
    final current = await _version(tx);
    if (backup.version == 5 &&
        current >= 6 &&
        backup.tables.containsKey('blocks')) {
      for (final row in backup.tables['blocks']!) {
        row.putIfAbsent('contextLabel', () => 'Work');
        row.putIfAbsent('allowedTaskIds', () => '[]');
        row.putIfAbsent('allowedCategories', () => '[]');
        row.putIfAbsent('unrestricted', () => 0);
        row.putIfAbsent('zoneId', () => null);
      }
    } else if (backup.version != current &&
        !(backup.version == 6 && current == 7) &&
        !(current >= 8 && backup.version >= 6 && backup.version < current)) {
      throw const FormatException(
          'Backup schema differs from this version of the app.');
    }
    if (current >= 7 && (backup.version == 5 || backup.version == 6)) {
      backup.tables.putIfAbsent('appearance_preferences', () => []);
    }
    if (current >= 8 && backup.version >= 5 && backup.version < 8) {
      for (final row in backup.tables['logs'] ?? <Row>[]) {
        row.putIfAbsent('definitionId', () => null);
      }
      for (final name in [
        ...TrackingStore.tableNames,
        'organization_categories',
        'organization_category_parents',
        'organization_tags',
        'organization_tag_parents',
        'organization_assignments',
        'organization_object_tags',
      ]) {
        backup.tables.putIfAbsent(name, () => []);
      }
    }
    if (current >= 9 && backup.version >= 5 && backup.version < 9) {
      backup.tables.putIfAbsent('day_plans', () => []);
      backup.tables.putIfAbsent('work_rules', () => []);
    }
    if (current >= 10 && backup.version >= 5 && backup.version < 10) {
      for (final name in ['logs', 'current_activities']) {
        for (final row in backup.tables[name] ?? <Row>[]) {
          row.putIfAbsent('performedSteps', () => null);
          row.putIfAbsent('customTitle', () => null);
        }
      }
    }
    final schema = await _schema(tx);
    if (backup.tables.length != schema.length ||
        !schema.keys.every(backup.tables.containsKey)) {
      throw const FormatException('Backup does not match the app tables.');
    }
    final plans = <DayPlan>[];
    for (final entry in schema.entries) {
      final columns = entry.value;
      for (final row in backup.tables[entry.key]!) {
        if (row.length != columns.length ||
            !columns.every((column) => row.containsKey(column['name']))) {
          throw FormatException('Unexpected fields in ${entry.key}.');
        }
        for (final column in columns) {
          final value = row[column['name']];
          final type = (column['type'] as String).toUpperCase();
          if (value == null) {
            if (column['notnull'] == 1 || (column['pk'] as int) != 0) {
              throw FormatException('Missing required field in ${entry.key}.');
            }
          } else if (!(type == 'TEXT' && value is String ||
              type == 'INTEGER' && value is int ||
              type == 'REAL' && value is num && value.isFinite)) {
            throw FormatException('Invalid data type in ${entry.key}.');
          }
        }
        final plan = _validateRecord(entry.key, row);
        if (plan != null) plans.add(plan);
      }
    }
    final definitions = backup.tables['work_definitions'];
    final taskIds =
        (backup.tables['tasks'] ?? []).map((row) => row['id']).toSet();
    final definitionIds =
        (definitions ?? <Row>[]).map((row) => row['id']).toSet();
    final logIds =
        (backup.tables['logs'] ?? <Row>[]).map((row) => row['id']).toSet();
    for (final row in [
      ...(backup.tables['logs'] ?? <Row>[]),
      ...(backup.tables['current_activities'] ?? <Row>[])
    ]) {
      final taskId = row['taskId'], definitionId = row['definitionId'];
      if (taskId != null && definitionId != null ||
          taskId != null && !taskIds.contains(taskId) ||
          definitionId != null && !definitionIds.contains(definitionId)) {
        throw const FormatException('Invalid recorded activity reference.');
      }
    }
    final ids = {...taskIds, ...definitionIds};
    final rules = <Object?>{};
    for (final row in backup.tables['work_rules'] ?? <Row>[]) {
      if (!ids.contains(row['id']) || !rules.add(row['id'])) {
        throw const FormatException('Unknown or duplicate Work rule.');
      }
    }
    final savedPlans = <String>{};
    final dates = <String>{};
    for (final plan in plans) {
      if (!savedPlans.add(plan.id)) {
        throw const FormatException('Duplicate plan identity.');
      }
      if (plan.date != null && !dates.add(dateKey(plan.date!))) {
        throw const FormatException('Duplicate scheduled day.');
      }
      for (final block in plan.blocks) {
        for (final item in block.items) {
          if (item.selected != null && !ids.contains(item.selected)) {
            throw const FormatException('Unknown object in saved day.');
          }
        }
      }
    }
    if ((backup.tables['current_activities'] ?? <Row>[])
        .any((row) => logIds.contains(row['id']))) {
      throw const FormatException(
          'An activity cannot be current and finalized.');
    }
    final eventRows = [...(backup.tables['sleep_events'] ?? <Row>[])]
      ..sort((a, b) {
        final byTime = (a['at'] as int).compareTo(b['at'] as int);
        return byTime != 0
            ? byTime
            : (a['sequence'] as int).compareTo(b['sequence'] as int);
      });
    try {
      deriveSleepSessions(eventRows.map(SleepEvent.fromRow).toList());
    } catch (_) {
      throw const FormatException('Invalid sleep event history.');
    }
    for (final row in backup.tables['blocks'] ?? <Row>[]) {
      if (!row.containsKey('contextLabel')) continue; // Generic test databases.
      final block = PilotBlock.fromRow(row);
      if (block.contextLabel.trim().isEmpty ||
          block.allowedTaskIds.any((id) => !taskIds.contains(id)) ||
          block.allowedCategories.any((category) => category.trim().isEmpty)) {
        throw const FormatException('Invalid block activity permissions.');
      }
      if (block.zoneId != null) {
        try {
          dateInZone(block.zoneId!, block.start);
        } catch (_) {
          throw const FormatException('Invalid scheduled block timezone.');
        }
      }
    }
    if (definitions != null) {
      WorkGraph(definitions
              .map((row) => WorkDefinition.fromRow(_payload(row)))
              .toList())
          .validate();
    }
    final goals = backup.tables['goals'];
    if (goals != null) {
      GoalGraph(
        goals.map((row) => Goal.fromRow(_payload(row))).toList(),
        (backup.tables['tasks'] ?? []).map(_task).toList(),
      ).validate();
    }
    return schema;
  }

  Row _payload(Row row) =>
      (jsonDecode(row['payload'] as String) as Map).cast<String, Object?>();

  PilotTask _task(Row row) {
    final steps = (jsonDecode(row['steps'] as String) as List)
        .map((value) =>
            PilotStep.fromRow((value as Map).cast<String, Object?>()))
        .toList();
    final ids = steps.map((step) => step.id).toSet();
    if (ids.length != steps.length) {
      throw const FormatException('Backup task contains duplicate actions.');
    }
    for (final step in steps) {
      final seen = {step.id};
      var parent = step.parentId;
      while (parent != null) {
        if (!ids.contains(parent) || !seen.add(parent)) {
          throw const FormatException('Invalid backup action hierarchy.');
        }
        parent = steps.firstWhere((item) => item.id == parent).parentId;
      }
    }
    return PilotTask(
      id: row['id'] as String,
      title: row['title'] as String,
      description: row['description'] as String,
      purpose: row['purpose'] as String,
      priority: row['priority'] as int,
      dueAt: maybeTime(row['dueAt']),
      completed: flag(row['completed']),
      archived: flag(row['archived']),
      category: row['category'] as String,
      tags: (jsonDecode(row['tags'] as String) as List).cast<String>().toList(),
      steps: steps,
      actionCompletion: flag(row['actionCompletion']),
    );
  }

  DayPlan? _validateRecord(String table, Row row) {
    try {
      switch (table) {
        case 'tasks':
          _task(row);
          break;
        case 'captures':
          PilotCapture.fromRow(row);
          break;
        case 'blocks':
          final block = PilotBlock.fromRow(row);
          validateInterval(block.start, block.end,
              latestStart: block.latestStart, latestEnd: block.latestEnd);
          break;
        case 'logs':
          final log = PilotLog.fromRow(row);
          validateInterval(log.start, log.end,
              latestStart: log.latestStart,
              latestEnd: log.latestEnd,
              fixedSeconds: log.fixedDurationSeconds);
          break;
        case 'current_activities':
          TrackingStore.validateActivity(CurrentActivity.fromRow(row));
          break;
        case 'sleep_events':
          SleepEvent.fromRow(row);
          break;
        case 'tracking_preferences':
          TrackingStore.validatePreferences(
              TrackingPreferences.fromRow(_payload(row)));
          break;
        case 'sessions':
          PilotSession.fromRow(row);
          break;
        case 'checkins':
          PilotCheckIn.fromRow(row);
          break;
        case 'reminders':
          PilotReminder.fromRow(row);
          break;
        case 'work_definitions':
          final definition = WorkDefinition.fromRow(_payload(row));
          if (definition.id != row['id']) {
            throw const FormatException('Mismatched work object identity.');
          }
          break;
        case 'goals':
          Goal.fromRow(_payload(row));
          break;
        case 'life_periods':
          LifePeriod.fromRow(_payload(row));
          break;
        case 'focus_lists':
          FocusList.fromRow(_payload(row));
          break;
        case 'day_plans':
          final payload = _payload(row);
          final plan = DayPlan.fromRow(payload);
          // DateTime.parse normalizes impossible dates, silently moving blocks.
          if (plan.id != row['id'] ||
              !payload.containsKey('date') ||
              plan.date?.toIso8601String() != payload['date']) {
            throw const FormatException('Mismatched day identity or date.');
          }
          plan.validate();
          return plan;
        case 'work_rules':
          WorkRule.values.byName(row['rule'] as String);
          break;
        case 'routine_templates':
          final template = RoutineTemplate.fromRow(_payload(row));
          final slots = <String>{};
          if (template.id != row['id'] ||
              template.capacityMinutes <= 0 ||
              template.anchorMinute < 0 ||
              template.anchorMinute >= 1440 ||
              template.slots.isEmpty ||
              template.slots.any((s) =>
                  !slots.add(s.id) ||
                  s.minutes <= 0 ||
                  s.relativeMinutes < 0 ||
                  (s.fixedMinute != null &&
                      (s.fixedMinute! < 0 || s.fixedMinute! >= 1440)))) {
            throw const FormatException('Invalid routine template.');
          }
          break;
        case 'repeat_rules':
          final rule = RepeatRule.fromRow(_payload(row));
          if (rule.id != row['id']) {
            throw const FormatException('Mismatched repeat rule identity.');
          }
          rule.expand(rule.startDay, rule.startDay);
          break;
        case 'review_settings':
          ReviewSettings.fromRow(_payload(row));
          break;
        case 'log_assessments':
          LogAssessment.fromRow(_payload(row));
          break;
        case 'state_samples':
          StateSample.fromRow(_payload(row));
          break;
        case 'alarm_rules':
          AlarmRule.fromRow(_payload(row)).validate();
          break;
        case 'checkin_settings':
          for (final question in jsonDecode(row['payload'] as String) as List) {
            CheckInQuestion.fromRow((question as Map).cast<String, Object?>());
          }
          break;
        case 'configurable_checkins':
          ConfigurableCheckIn.fromRow(_payload(row));
          break;
        case 'appearance_preferences':
          if (row['id'] != 1) {
            throw const FormatException(
                'Invalid appearance preference identity.');
          }
          AppearancePreferences.fromRow(row);
          break;
        default:
          if (row.containsKey('payload')) jsonDecode(row['payload'] as String);
      }
    } catch (_) {
      throw FormatException('Invalid record contents in $table.');
    }
    return null;
  }

  /// Parent tables are imported first, then children. Reverse for replacement.
  Future<List<String>> _dependencyOrder(
      DatabaseExecutor tx, Iterable<String> names) async {
    final dependencies = <String, Set<String>>{};
    for (final name in names) {
      final keys = await tx.rawQuery('PRAGMA foreign_key_list("$name")');
      dependencies[name] = keys.map((row) => row['table'] as String).toSet();
    }
    final result = <String>[];
    while (result.length < dependencies.length) {
      final ready = dependencies.keys.where((name) =>
          !result.contains(name) && dependencies[name]!.every(result.contains));
      if (ready.isEmpty) throw StateError('Unsupported cyclic schema.');
      result.addAll(ready.toList());
    }
    return result;
  }

  Future<void> _checkIntegrity(DatabaseExecutor tx) async {
    final integrity = await tx.rawQuery('PRAGMA integrity_check');
    final foreignKeys = await tx.rawQuery('PRAGMA foreign_key_check');
    if (integrity.length != 1 ||
        integrity.single.values.single != 'ok' ||
        foreignKeys.isNotEmpty) {
      throw StateError('Database integrity check failed.');
    }
  }
}

class _Backup {
  _Backup(this.createdAt, this.version, this.tables);
  final DateTime createdAt;
  final int version;
  final Map<String, List<Row>> tables;
  BackupSummary get summary => BackupSummary(createdAt, version,
      tables.map((name, rows) => MapEntry(name, rows.length)));
}
