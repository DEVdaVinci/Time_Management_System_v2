import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/appearance_store.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/pilot_store.dart';

void main() {
  test(
      'appearance persists across reopen and restores from backup, with v6 default fallback',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('tms_appearance_');
    final path = '${directory.path}/pilot.sqlite';
    SQLitePilotStore? store;
    try {
      store = await SQLitePilotStore.open(path: path);
      await store.saveTask(const PilotTask(id: 'a', title: 'Retained task'));
      expect(
          (await store.appearance.load()).accent, AppearanceAccent.grayscale);
      const appearance = AppearancePreferences(
          mode: AppearanceMode.dark, accent: AppearanceAccent.violet);
      await store.appearance.save(appearance);
      final current = await store.backup.exportJson();
      await store.close();
      store = await SQLitePilotStore.open(path: path);
      expect((await store.appearance.load()).mode, AppearanceMode.dark);
      expect((await store.appearance.load()).accent, AppearanceAccent.violet);
      final older = jsonDecode(current) as Map;
      older['schemaVersion'] = 6;
      (older['tables'] as Map).remove('appearance_preferences');
      await store.backup.restoreJson(jsonEncode(older));
      expect((await store.appearance.load()).mode, AppearanceMode.system);
      expect((await store.tasks()).single.title, 'Retained task');
      await store.backup.restoreJson(current);
      expect((await store.appearance.load()).accent, AppearanceAccent.violet);
      await store.close();
      store = null;
      final db = await openDatabase(path);
      await db.execute('DROP TABLE appearance_preferences');
      await db.setVersion(6);
      await db.close();
      store = await SQLitePilotStore.open(path: path);
      expect(
          (await store.appearance.load()).accent, AppearanceAccent.grayscale);
      expect((await store.tasks()).single.title, 'Retained task');
    } finally {
      await store?.close();
      await deleteDatabase(path);
      await directory.delete();
    }
  });
}
