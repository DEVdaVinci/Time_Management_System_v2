import 'package:sqflite/sqflite.dart';

enum AppearanceMode { system, light, dark }

enum AppearanceAccent { grayscale, slate, violet }

class AppearancePreferences {
  const AppearancePreferences({
    this.mode = AppearanceMode.system,
    this.accent = AppearanceAccent.grayscale,
  });

  final AppearanceMode mode;
  final AppearanceAccent accent;

  factory AppearancePreferences.fromRow(Map<String, Object?> row) =>
      AppearancePreferences(
        mode: AppearanceMode.values.byName(row['mode'] as String),
        accent: AppearanceAccent.values.byName(row['accent'] as String),
      );
}

class AppearanceStore {
  AppearanceStore.on(this._db);
  final Database _db;

  static Future<void> createSchema(DatabaseExecutor db) => db.execute(
      'CREATE TABLE IF NOT EXISTS appearance_preferences('
      'id INTEGER PRIMARY KEY CHECK(id=1), mode TEXT NOT NULL, accent TEXT NOT NULL)');

  Future<AppearancePreferences> load() async {
    final rows = await _db.query('appearance_preferences', where: 'id=1');
    return rows.isEmpty
        ? const AppearancePreferences()
        : AppearancePreferences.fromRow(rows.single);
  }

  Future<void> save(AppearancePreferences preferences) async {
    await _db.insert(
      'appearance_preferences',
      {
        'id': 1,
        'mode': preferences.mode.name,
        'accent': preferences.accent.name
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
