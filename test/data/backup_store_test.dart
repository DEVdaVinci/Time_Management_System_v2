import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/backup_store.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/ui/backup_home.dart';

void main() {
  late Database db;
  late BackupStore backup;
  var notifications = 0;

  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 4,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, _) async {
            await db.execute('CREATE TABLE parents(id TEXT PRIMARY KEY, '
                'title TEXT NOT NULL)');
            await db.execute('CREATE TABLE children(id TEXT PRIMARY KEY, '
                'parentId TEXT NOT NULL REFERENCES parents(id))');
          },
        ));
    await db.insert('parents', {'id': 'p', 'title': 'Original'});
    await db.insert('children', {'id': 'c', 'parentId': 'p'});
    notifications = 0;
    backup = BackupStore.on(db, onRestored: () => notifications++);
  });

  tearDown(() => db.close());

  test('round trip restores parent and child atomically', () async {
    final exported = await backup.exportJson();
    final summary = await backup.inspect(exported);
    expect(summary.schemaVersion, 4);
    expect(summary.recordCount, 2);
    await db.update('parents', {'title': 'Updated'});
    await backup.restoreJson(exported);
    expect((await db.query('parents')).single['title'], 'Original');
    expect((await db.query('children')).single['parentId'], 'p');
    expect(notifications, 1);
  });

  test('foreign key violation rolls back the original database', () async {
    final data = jsonDecode(await backup.exportJson()) as Map;
    (data['tables']['children'] as List).single['parentId'] = 'missing';
    await expectLater(backup.restoreJson(jsonEncode(data)), throwsA(anything));
    expect((await db.query('parents')).single['title'], 'Original');
    expect((await db.query('children')).single['parentId'], 'p');
    expect(notifications, 0);
  });

  test('reject a different schema without changing records', () async {
    final data = jsonDecode(await backup.exportJson()) as Map;
    data['schemaVersion'] = 999;
    await expectLater(
        backup.restoreJson(jsonEncode(data)), throwsFormatException);
    expect((await db.query('parents')).single['title'], 'Original');
    expect(notifications, 0);
  });

  testWidgets('restore requires confirmation', (tester) async {
    final preview = _PreviewBackupStore(db);
    const channel = MethodChannel('tms/backup');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => '{}');
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(home: BackupHome(store: preview)));
    await tester.tap(find.text('Restore from backup'));
    // The loading indicator remains animated under the confirmation dialog.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Replace current records?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(preview.restoreCount, 0);
  });

  test('round trip covers actual pilot database tables', () async {
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('tms_backup_test_');
    final path = '${directory.path}/pilot.sqlite';
    final pilot = await SQLitePilotStore.open(path: path);
    try {
      final appDb = await openDatabase(path);
      final appBackup = BackupStore.on(appDb);
      const original = PilotTask(id: 'book', title: 'Read book');
      await pilot.saveTask(original);
      final exported = await appBackup.exportJson();
      final summary = await appBackup.inspect(exported);
      expect(summary.tables['tasks'], 1);
      expect(summary.tables, contains('work_definitions'));
      expect(summary.tables, contains('alarm_rules'));
      await pilot.saveTask(const PilotTask(id: 'new', title: 'New'));
      await appBackup.restoreJson(exported);
      expect((await pilot.tasks()).map((task) => task.id), ['book']);
    } finally {
      await pilot.close();
      await deleteDatabase(path);
      await directory.delete();
    }
  });
}

class _PreviewBackupStore extends BackupStore {
  _PreviewBackupStore(super.db) : super.on();
  int restoreCount = 0;

  @override
  Future<BackupSummary> inspect(String text) async =>
      BackupSummary(DateTime(2026, 12, 19), 4, {'tasks': 1});

  @override
  Future<void> restoreJson(String text) async {
    restoreCount++;
  }
}
