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
      final tables = older['tables'] as Map;
      for (final name in [
        'appearance_preferences',
        'current_activities',
        'sleep_events',
        'tracking_preferences',
        'organization_categories',
        'organization_category_parents',
        'organization_tags',
        'organization_tag_parents',
        'organization_assignments',
        'organization_object_tags'
      ]) {
        tables.remove(name);
      }
      for (final row in tables['logs'] as List) {
        (row as Map).remove('definitionId');
      }
      await store.backup.restoreJson(jsonEncode(older));
      expect((await store.appearance.load()).mode, AppearanceMode.system);
      expect((await store.tasks()).single.title, 'Retained task');
      await store.backup.restoreJson(current);
      expect((await store.appearance.load()).accent, AppearanceAccent.violet);
      // Physical v6 migration is covered by the frozen-schema fixture in
      // pilot_database_test; dropping only appearance on a v8 DB is not v6.
    } finally {
      await store?.close();
      await deleteDatabase(path);
      await directory.delete();
    }
  });
}
