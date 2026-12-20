import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/planning.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/templates.dart';
import 'package:time_management_system/ui/planning_home.dart';
import 'package:time_management_system/ui/pilot_home.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester
      .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await tester.pump(const Duration(milliseconds: 400));
  for (var i = 0;
      i < 25 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.first);
  await tester.pump();
  await tester.tap(finder.first);
  await _settle(tester);
}

Finder _field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label);
Future<SQLitePilotStore> _open(WidgetTester tester) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final store = await tester
      .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath));
  await tester.binding.setSurfaceSize(const Size(412, 840));
  return store!;
}

Future<void> _close(WidgetTester tester, SQLitePilotStore store) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await tester.runAsync(() => store.close());
  await tester.binding.setSurfaceSize(null);
}

void main() {
  testWidgets(
      'planning builds a task from multiple reusable Actions and links a routine to a life period',
      (tester) async {
    final store = await _open(tester);
    try {
      await tester.runAsync(() async {
        await store.planning.saveDefinition(const WorkDefinition(
            id: 'read', title: 'Read pages', kind: WorkKind.action));
        await store.planning.saveDefinition(const WorkDefinition(
            id: 'notes', title: 'Write notes', kind: WorkKind.action));
        await store.templates.saveTemplate(const RoutineTemplate(
            id: 'routine',
            title: 'Evening routine',
            capacityMinutes: 30,
            slots: [
              TemplateSlot(id: 'slot', minutes: 30, category: 'Study'),
            ]));
      });
      await tester.pumpWidget(MaterialApp(
          home: PlanningHome(
              store: store.planning,
              pilot: store,
              templates: store.templates)));
      await _settle(tester);
      await _tap(tester, find.text('Create task from definitions'));
      await tester.enterText(_field('Task title'), 'Study session');
      await _tap(tester, find.text('Read pages · action'));
      await _tap(tester, find.text('Write notes · action'));
      await _tap(tester, find.text('Save'));
      await _settle(tester);
      final tasks = await tester.runAsync(store.tasks);
      expect(tasks!.single.title, 'Study session');
      expect(tasks.single.steps.map((step) => step.sourceId).toSet(),
          {'read', 'notes'});
      final heading = find.text('Life Plan');
      await tester.ensureVisible(heading);
      await tester.pump();
      final section =
          find.ancestor(of: heading, matching: find.byType(Column)).first;
      await _tap(
          tester, find.descendant(of: section, matching: find.text('Add')));
      await tester.enterText(_field('Title'), 'Winter priorities');
      await _tap(tester, find.text('Evening routine'));
      await _tap(tester, find.text('Save'));
      await _settle(tester);
      final periods = await tester.runAsync(store.planning.periods);
      expect(periods!.single.title, 'Winter priorities');
      expect(periods.single.templateIds, ['routine']);
      expect(tester.takeException(), isNull);
    } finally {
      await _close(tester, store);
    }
  });
  testWidgets(
      'schedule context editor saves an allowed task, category and custom label',
      (tester) async {
    final store = await _open(tester);
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 10);
    try {
      await tester.runAsync(() async {
        await store.saveTask(const PilotTask(
            id: 'anchor', title: 'Study anchor', category: 'Learning'));
        await store.saveTask(const PilotTask(
            id: 'alt', title: 'Walk outside', category: 'Health'));
        await store.saveBlock(PilotBlock(
            id: 'block',
            taskId: 'anchor',
            start: start,
            end: start.add(const Duration(hours: 1))));
      });
      await tester.pumpWidget(MaterialApp(home: PilotHome(store: store)));
      await _settle(tester);
      await _tap(
          tester,
          find.descendant(
              of: find.byType(NavigationBar), matching: find.text('Calendar')));
      await _tap(tester, find.text('Agenda view'));
      await _tap(tester, find.text('Study anchor'));
      await _tap(tester, find.text('Fixed times'));
      for (var i = 0; i < 4; i++) {
        await _tap(tester, find.text('OK'));
      }
      await tester.enterText(_field('Context label'), 'Open afternoon');
      await _tap(tester, find.text('Walk outside'));
      await _tap(tester, find.text('Health'));
      await _tap(tester, find.text('Save time block'));
      await _settle(tester);
      final blocks = await tester.runAsync(store.blocks);
      final block = blocks!.single;
      expect(block.contextLabel, 'Open afternoon');
      expect(block.allowedTaskIds, ['alt']);
      expect(block.allowedCategories, ['Health']);
      expect(block.unrestricted, false);
      expect(block.start, start);
      expect(tester.takeException(), isNull);
    } finally {
      await _close(tester, store);
    }
  });
}
