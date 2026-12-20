import 'package:sqflite/sqflite.dart';

class VoicePreferences {
  const VoicePreferences(
      {this.speak = true, this.reviewText = true, this.handsFree = false});
  final bool speak, reviewText, handsFree;
}

class VoicePreferencesStore {
  VoicePreferencesStore.on(this._db);
  final Database _db;
  static Future<void> createSchema(DatabaseExecutor db) => db.execute(
      'CREATE TABLE IF NOT EXISTS voice_preferences(id INTEGER PRIMARY KEY CHECK(id=1), speak INTEGER NOT NULL, reviewText INTEGER NOT NULL, handsFree INTEGER NOT NULL)');
  Future<VoicePreferences> load() async {
    final rows = await _db.query('voice_preferences', where: 'id=1');
    if (rows.isEmpty) return const VoicePreferences();
    final row = rows.single;
    return VoicePreferences(
        speak: row['speak'] == 1,
        reviewText: row['reviewText'] == 1,
        handsFree: row['handsFree'] == 1);
  }

  Future<void> save(VoicePreferences preferences) async {
    await _db.insert(
        'voice_preferences',
        {
          'id': 1,
          'speak': preferences.speak ? 1 : 0,
          'reviewText': preferences.reviewText ? 1 : 0,
          'handsFree': preferences.handsFree ? 1 : 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
