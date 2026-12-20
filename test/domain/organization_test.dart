import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/organization_store.dart';

void main() {
  const task = ObjectRef(OrganizationKind.task, 't');
  const data = OrganizationSnapshot(categories: [
    CategoryNode(id: 'root', title: 'Personal'),
    CategoryNode(id: 'child', title: 'Fitness', parentId: 'root'),
  ], tags: [
    TagNode(id: 'physical', title: 'Physical'),
    TagNode(id: 'power', title: 'Power'),
    TagNode(
        id: 'training', title: 'Training', parentIds: ['physical', 'power']),
  ], assignments: [
    OrganizationAssignment(ref: task, categoryId: 'child', tagIds: ['training'])
  ]);

  test('category ancestor and multiple tag ancestors match', () {
    data.validate();
    expect(data.categoryMatches(task, 'root'), true);
    expect(data.categoryPath('child'), 'Personal / Fitness');
    expect(data.tagMatches(task, 'physical'), true);
    expect(data.tagMatches(task, 'power'), true);
    expect(data.assignedTags(task).single.id, 'training');
    expect(
        data.tagMatches(const ObjectRef(OrganizationKind.action, 't'), 'power'),
        false);
  });
  test('reject cyclic category and tag relationships', () {
    expect(
        () => const OrganizationSnapshot(categories: [
              CategoryNode(id: 'a', title: 'A', parentId: 'b'),
              CategoryNode(id: 'b', title: 'B', parentId: 'a'),
            ]).validate(),
        throwsArgumentError);
    expect(
        () => const OrganizationSnapshot(tags: [
              TagNode(id: 'a', title: 'A', parentIds: ['b']),
              TagNode(id: 'b', title: 'B', parentIds: ['a']),
            ]).validate(),
        throwsArgumentError);
  });
  test('database preserves migration and rolls back cyclic edits', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('PRAGMA foreign_keys = ON');
    await db.execute(
        'CREATE TABLE tasks(id TEXT PRIMARY KEY,category TEXT,tags TEXT)');
    await db.insert('tasks',
        {'id': 't', 'category': 'Existing', 'tags': '["First","Second"]'});
    await OrganizationStore.createSchema(db);
    await OrganizationStore.migrateLegacyTasks(db);
    await OrganizationStore.migrateLegacyTasks(db, taskId: 't');
    final store = OrganizationStore.on(db);
    final existing = await store.snapshot();
    expect(existing.assignedCategory(task)?.title, 'Existing');
    expect(
        existing.assignedTags(task).map((t) => t.title), ['First', 'Second']);
    for (final c in data.categories) {
      await store.saveCategory(c);
    }
    for (final t in data.tags) {
      await store.saveTag(t);
    }
    await expectLater(
        store.saveCategory(
            const CategoryNode(id: 'root', title: 'Root', parentId: 'child')),
        throwsArgumentError);
    await expectLater(
        store.saveTag(const TagNode(
            id: 'physical', title: 'Physical', parentIds: ['training'])),
        throwsArgumentError);
    await store.saveAssignment(data.assignments.single);
    await OrganizationStore.validateSnapshot(db);
    final persisted = await store.snapshot();
    expect(persisted.categoryMatches(task, 'root'), true);
    expect(persisted.tagMatches(task, 'physical'), true);
    expect((await db.query('tasks')).single['category'], 'Fitness');
    expect((await db.query('tasks')).single['tags'], '["Training"]');
  });
}
