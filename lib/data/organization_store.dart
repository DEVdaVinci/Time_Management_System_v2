import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import '../domain/organization.dart';
import '../domain/pilot_store.dart';

export '../domain/organization.dart';

class OrganizationStore {
  OrganizationStore.on(this._db, {this.onChanged});
  final Database _db;
  final void Function()? onChanged;

  static Future<void> createSchema(DatabaseExecutor db) async {
    for (final statement in [
      'CREATE TABLE IF NOT EXISTS organization_categories (id TEXT PRIMARY KEY NOT NULL,title TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS organization_category_parents (categoryId TEXT PRIMARY KEY NOT NULL REFERENCES organization_categories(id),parentId TEXT NOT NULL REFERENCES organization_categories(id))',
      'CREATE TABLE IF NOT EXISTS organization_tags (id TEXT PRIMARY KEY NOT NULL,title TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS organization_tag_parents (tagId TEXT NOT NULL REFERENCES organization_tags(id),parentId TEXT NOT NULL REFERENCES organization_tags(id),PRIMARY KEY(tagId,parentId))',
      'CREATE TABLE IF NOT EXISTS organization_assignments (kind TEXT NOT NULL,objectId TEXT NOT NULL,categoryId TEXT REFERENCES organization_categories(id),PRIMARY KEY(kind,objectId))',
      'CREATE TABLE IF NOT EXISTS organization_object_tags (kind TEXT NOT NULL,objectId TEXT NOT NULL,tagId TEXT NOT NULL REFERENCES organization_tags(id),PRIMARY KEY(kind,objectId,tagId),FOREIGN KEY(kind,objectId) REFERENCES organization_assignments(kind,objectId))',
    ]) {
      await db.execute(statement);
    }
  }

  static Future<void> migrateLegacyTasks(DatabaseExecutor db,
      {String? taskId}) async {
    final categories = <String, String>{};
    final tags = <String, String>{};
    Future<String> find(
        String title, String table, Map<String, String> cached) async {
      if (cached.containsKey(title)) return cached[title]!;
      final records = await db.query(table,
          where: 'title = ?', whereArgs: [title], limit: 1);
      final id = records.firstOrNull?['id'] as String? ?? newId();
      if (records.isEmpty) await db.insert(table, {'id': id, 'title': title});
      return cached[title] = id;
    }

    for (final task in await db.query('tasks',
        columns: ['id', 'category', 'tags'],
        where: taskId == null ? null : 'id = ?',
        whereArgs: taskId == null ? null : [taskId])) {
      final objectId = task['id'] as String;
      if ((await db.query('organization_assignments',
              where: 'kind = ? AND objectId = ?',
              whereArgs: ['task', objectId],
              limit: 1))
          .isNotEmpty) continue;
      final category = (task['category'] as String).trim();
      final taskTags = (jsonDecode(task['tags'] as String) as List)
          .cast<String>()
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toSet();
      if (category.isEmpty && taskTags.isEmpty) continue;
      final categoryId = category.isEmpty
          ? null
          : await find(category, 'organization_categories', categories);
      await db.insert('organization_assignments',
          {'kind': 'task', 'objectId': objectId, 'categoryId': categoryId});
      for (final tag in taskTags) {
        final tagId = await find(tag, 'organization_tags', tags);
        await db.insert('organization_object_tags',
            {'kind': 'task', 'objectId': objectId, 'tagId': tagId});
      }
    }
  }

  Future<OrganizationSnapshot> snapshot() => _db.transaction(_snapshot);

  static Future<OrganizationSnapshot> _snapshot(DatabaseExecutor db) async {
    final categoryParents = {
      for (final r in await db.query('organization_category_parents'))
        r['categoryId'] as String: r['parentId'] as String
    };
    final tagParents = <String, List<String>>{};
    for (final r in await db.query('organization_tag_parents')) {
      (tagParents[r['tagId'] as String] ??= []).add(r['parentId'] as String);
    }
    ObjectRef ref(Map<String, Object?> r) => ObjectRef(
        OrganizationKind.values.byName(r['kind'] as String),
        r['objectId'] as String);
    final objectTags = <ObjectRef, List<String>>{};
    for (final r in await db.query('organization_object_tags')) {
      (objectTags[ref(r)] ??= []).add(r['tagId'] as String);
    }
    return OrganizationSnapshot(
      categories: [
        for (final r in await db.query('organization_categories',
            orderBy: 'title COLLATE NOCASE'))
          CategoryNode(
              id: r['id'] as String,
              title: r['title'] as String,
              parentId: categoryParents[r['id']])
      ],
      tags: [
        for (final r in await db.query('organization_tags',
            orderBy: 'title COLLATE NOCASE'))
          TagNode(
              id: r['id'] as String,
              title: r['title'] as String,
              parentIds: tagParents[r['id']] ?? [])
      ],
      assignments: [
        for (final r in await db.query('organization_assignments'))
          OrganizationAssignment(
              ref: ref(r),
              categoryId: r['categoryId'] as String?,
              tagIds: objectTags[ref(r)] ?? [])
      ],
    );
  }

  static Future<void> validateSnapshot(DatabaseExecutor db) async {
    final snapshot = await _snapshot(db);
    snapshot.validate();
    for (final assignment in snapshot.assignments) {
      await _validateObject(db, assignment.ref);
    }
  }

  static Future<void> _validateObject(
      DatabaseExecutor db, ObjectRef ref) async {
    final table = switch (ref.kind) {
      OrganizationKind.task => 'tasks',
      OrganizationKind.goal => 'goals',
      _ => 'work_definitions',
    };
    final records =
        await db.query(table, where: 'id = ?', whereArgs: [ref.id], limit: 1);
    if (records.isEmpty) throw ArgumentError('Unknown ${ref.kind.name}.');
    if (table == 'work_definitions') {
      final kind =
          (jsonDecode(records.single['payload'] as String) as Map)['kind'];
      // An undefined object occupies the generic activity picker slot until typed.
      if (kind != ref.kind.name &&
          !(kind == 'undefined' && ref.kind == OrganizationKind.activity)) {
        throw ArgumentError('Work definition kind does not match assignment.');
      }
    }
  }

  /// Move the parent and its tag links inside the caller's classification write.
  /// Create parents before children so this also works with immediate foreign keys.
  static Future<void> promoteAssignment(
      DatabaseExecutor db, String id, OrganizationKind kind) async {
    if (kind == OrganizationKind.activity) return;
    const where = 'kind = ? AND objectId = ?';
    final keys = ['activity', id];
    final previous = await db.query('organization_assignments',
        where: where, whereArgs: keys);
    if (previous.isEmpty) return;
    await db.insert(
        'organization_assignments', {...previous.single, 'kind': kind.name});
    for (final tag in await db.query('organization_object_tags',
        where: where, whereArgs: keys)) {
      await db.insert('organization_object_tags', {...tag, 'kind': kind.name});
    }
    await db.delete('organization_object_tags', where: where, whereArgs: keys);
    await db.delete('organization_assignments', where: where, whereArgs: keys);
    if (kind == OrganizationKind.task) {
      await _syncTask(db, await _snapshot(db), ObjectRef(kind, id));
    }
  }

  Future<void> _write(Future<void> Function(Transaction) operation) async {
    await _db.transaction(operation);
    onChanged?.call();
  }

  Future<void> _upsert(
      DatabaseExecutor db, String table, Map<String, Object?> row) async {
    if (await db.update(table, row, where: 'id = ?', whereArgs: [row['id']]) ==
        0) await db.insert(table, row);
  }

  Future<void> saveCategory(CategoryNode node) => _write((db) async {
        await _upsert(db, 'organization_categories',
            {'id': node.id, 'title': node.title.trim()});
        await db.delete('organization_category_parents',
            where: 'categoryId = ?', whereArgs: [node.id]);
        if (node.parentId != null) {
          await db.insert('organization_category_parents',
              {'categoryId': node.id, 'parentId': node.parentId});
        }
        final data = await _snapshot(db);
        data.validate();
        await _syncTasks(db, data);
      });
  Future<void> saveTag(TagNode node) => _write((db) async {
        await _upsert(db, 'organization_tags',
            {'id': node.id, 'title': node.title.trim()});
        await db.delete('organization_tag_parents',
            where: 'tagId = ?', whereArgs: [node.id]);
        for (final parent in node.parentIds.toSet()) {
          await db.insert('organization_tag_parents',
              {'tagId': node.id, 'parentId': parent});
        }
        final data = await _snapshot(db);
        data.validate();
        await _syncTasks(db, data);
      });
  Future<void> saveAssignment(OrganizationAssignment assignment) =>
      _write((db) async {
        await _validateObject(db, assignment.ref);
        final ref = assignment.ref;
        final key = {'kind': ref.kind.name, 'objectId': ref.id};
        const where = 'kind = ? AND objectId = ?';
        final args = [ref.kind.name, ref.id];
        await db.delete('organization_object_tags',
            where: where, whereArgs: args);
        // A work definition may have changed kind.
        if (ref.kind == OrganizationKind.action ||
            ref.kind == OrganizationKind.activity) {
          final previous = [
            ref.kind == OrganizationKind.action ? 'activity' : 'action',
            ref.id
          ];
          await db.delete('organization_object_tags',
              where: where, whereArgs: previous);
          await db.delete('organization_assignments',
              where: where, whereArgs: previous);
        }
        final row = {...key, 'categoryId': assignment.categoryId};
        if (await db.update('organization_assignments', row,
                where: where, whereArgs: args) ==
            0) await db.insert('organization_assignments', row);
        for (final tag in assignment.tagIds.toSet()) {
          await db.insert('organization_object_tags', {...key, 'tagId': tag});
        }
        final data = await _snapshot(db);
        data.validate();
        if (ref.kind == OrganizationKind.task) await _syncTask(db, data, ref);
      });
  static Future<void> _syncTask(
      DatabaseExecutor db, OrganizationSnapshot data, ObjectRef ref) async {
    await db.update(
        'tasks',
        {
          'category': data.assignedCategory(ref)?.title ?? '',
          'tags':
              jsonEncode(data.assignedTags(ref).map((t) => t.title).toList())
        },
        where: 'id = ?',
        whereArgs: [ref.id]);
  }

  static Future<void> _syncTasks(
      DatabaseExecutor db, OrganizationSnapshot data) async {
    for (final a
        in data.assignments.where((a) => a.ref.kind == OrganizationKind.task)) {
      await _syncTask(db, data, a.ref);
    }
  }

  Future<void> deleteCategory(String id) => _write((db) async {
        final data = await _snapshot(db);
        if (data.categories.any((c) => c.parentId == id) ||
            data.assignments.any((a) => a.categoryId == id)) {
          throw StateError(
              'Move child categories and assignments before deleting.');
        }
        await db.delete('organization_category_parents',
            where: 'categoryId = ?', whereArgs: [id]);
        await db.delete('organization_categories',
            where: 'id = ?', whereArgs: [id]);
      });
  Future<void> deleteTag(String id) => _write((db) async {
        final data = await _snapshot(db);
        if (data.tags.any((t) => t.parentIds.contains(id)) ||
            data.assignments.any((a) => a.tagIds.contains(id))) {
          throw StateError(
              'Remove child tag links and assignments before deleting.');
        }
        await db.delete('organization_tag_parents',
            where: 'tagId = ?', whereArgs: [id]);
        await db.delete('organization_tags', where: 'id = ?', whereArgs: [id]);
      });
}
