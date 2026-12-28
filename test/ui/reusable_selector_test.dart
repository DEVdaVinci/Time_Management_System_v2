import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/day_plan.dart';
import 'package:time_management_system/domain/organization.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/ui/object_selector.dart';
import 'package:time_management_system/ui/shared_object.dart';

Future<void> _click(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pump();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Future<void> _settleDb(WidgetTester tester) async {
  for (var n = 0;
      n < 50 && (n < 3 || find.text('Save definition').evaluate().isNotEmpty);
      n++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 55)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pumpAndSettle();
  expect(find.text('Save definition'), findsNothing);
}

Future<void> _show(
    WidgetTester tester, VoidCallback Function(BuildContext) action) async {
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Builder(
              builder: (ctx) => FilledButton(
                  onPressed: action(ctx), child: const Text('Open'))))));
  await _click(tester, find.text('Open'));
}

void main() {
  testWidgets(
      'short keyboard viewport keeps search matches and undefined creation accessible',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 620));
    tester.view.viewInsets =
        FakeViewPadding(bottom: 260 * tester.view.devicePixelRatio);
    addTearDown(() async {
      tester.view.resetViewInsets();
      await tester.binding.setSurfaceSize(null);
    });
    const ref = ObjectRef(OrganizationKind.activity, 'food');
    const existing =
        SelectableObject(ref: ref, title: 'Getting food', undefined: true);
    List<ObjectRef>? returned;
    var typed = '';
    await _show(
        tester,
        (ctx) => () async {
              returned = await showObjectSelector(ctx,
                  objects: const [existing],
                  organization: const OrganizationSnapshot(),
                  multiple: false,
                  onQuickCreate: (v) async {
                    typed = v;
                    return existing;
                  },
                  onCreate: (_) async => null);
            });
    await tester.enterText(find.byType(TextField), 'getting');
    await tester.pumpAndSettle();
    expect(find.text('Undefined'), findsOneWidget);
    expect(find.text('activity · Undefined'), findsNothing);
    await _click(tester, find.text('Getting food'));
    expect(typed, isEmpty);
    expect(returned, [ref]);
    await _click(tester, find.text('Open'));
    await tester.enterText(find.byType(TextField), '   Getting food   ');
    await tester.pumpAndSettle();
    await _click(tester, find.text('Create now, define later'));
    expect(typed, 'Getting food');
    expect(returned, [ref]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'multiple picker preserves earlier choices, clears filters and coalesces duplicate creation callbacks',
      (tester) async {
    const initial = ObjectRef(OrganizationKind.task, 'a');
    const created = ObjectRef(OrganizationKind.activity, 'b');
    List<ObjectRef>? returned;
    await _show(
        tester,
        (ctx) => () async {
              returned = await showObjectSelector(ctx,
                  allowedKinds: {
                    OrganizationKind.task,
                    OrganizationKind.activity
                  },
                  objects: const [
                    SelectableObject(ref: initial, title: 'Read')
                  ],
                  selected: {initial},
                  organization: const OrganizationSnapshot(),
                  onQuickCreate: (v) async => const SelectableObject(
                      ref: created, title: 'Pickup', undefined: true));
            });
    for (final query in ['Pick', 'Pickup']) {
      await tester.enterText(find.byType(TextField), query);
      await _click(tester, find.text('Create now, define later'));
      expect(find.text('Pickup'), findsOneWidget);
      expect(find.text('2 selected'), findsOneWidget);
    }
    await _click(tester, find.text('Select'));
    expect(returned, unorderedEquals([initial, created]));
  });

  testWidgets(
      'capture search text, reuse its ID, define task once and review custom occurrence separately',
      (tester) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final store = (await tester
        .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath)))!;
    await tester.binding.setSurfaceSize(const Size(390, 800));
    try {
      SharedObject? saved;
      List<ObjectRef>? result;
      final choices = <SelectableObject>[];
      await _show(
          tester,
          (ctx) => () async {
                result = await showObjectSelector(ctx,
                    organization: const OrganizationSnapshot(),
                    objects: choices,
                    multiple: false, onQuickCreate: (name) async {
                  final o = await editShared(ctx, store, null, initial: name);
                  if (o == null) return null;
                  saved = o;
                  final item = SelectableObject(
                      title: o.title,
                      ref: ObjectRef(OrganizationKind.activity, o.id),
                      undefined: o.kind == 'undefined');
                  choices.add(item);
                  return item;
                });
              });
      await tester.enterText(find.byType(TextField), 'Food run');
      await _click(tester, find.text('Create now, define later'));
      expect(find.widgetWithText(TextFormField, 'Food run'), findsOneWidget);
      await _click(tester, find.text('Save definition'));
      await _settleDb(tester);
      final original = saved!;
      expect(original.kind, 'undefined');
      expect(result!.single.id, original.id);
      await _click(tester, find.text('Open'));
      await tester.enterText(find.byType(TextField), 'Food');
      await tester.pumpAndSettle();
      await _click(tester, find.text('Food run'));
      expect(result!.single.id, original.id);
      await tester.runAsync(() => store.saveLog(PilotLog(
          id: 'first',
          title: 'Rainy trip',
          notes: 'waited five minutes',
          definitionId: original.id,
          start: DateTime(2026, 11, 12, 10),
          end: DateTime(2026, 11, 12, 11))));
      await tester.pumpWidget(const SizedBox());
      await _show(
          tester,
          (ctx) => () async {
                final o = await editShared(ctx, store, original);
                if (o != null) saved = o;
              });
      await tester.enterText(find.byType(TextFormField), 'Pick up food');
      await _click(tester, find.text('Undefined').first);
      await _click(tester, find.text('Task').last);
      await _click(tester, find.text('Automatic').first);
      await _click(tester, find.text('Counts as Work').last);
      await _click(tester, find.text('Save definition'));
      await _settleDb(tester);
      expect(saved!.subject.taskId, original.id);
      expect(saved!.rule, WorkRule.include);
      final entry = (await tester.runAsync(store.logs))!.single;
      expect(entry.taskId, original.id);
      expect(saved!.display(entry.title), 'Rainy trip · Pick up food');
      expect(entry.notes, 'waited five minutes');
      await tester.runAsync(() => store.saveTask(PilotTask(
              id: original.id,
              title: 'Pick up food',
              steps: const [
                PilotStep(id: 's1', title: 'Order'),
                PilotStep(id: 's2', title: 'Drive')
              ])));
      await tester.pumpWidget(const SizedBox());
      await _show(
          tester,
          (ctx) => () async {
                final updated = await editShared(ctx, store, saved);
                if (updated != null) saved = updated;
              });
      await tester.enterText(find.byType(TextFormField), 'Get food');
      await _click(tester, find.text('Save definition'));
      await _settleDb(tester);
      expect(saved!.steps, ['Order', 'Drive']);
      expect(saved!.rule, WorkRule.include);
      expect(saved!.display(entry.title), 'Rainy trip · Get food');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(store.close);
      await tester.binding.setSurfaceSize(null);
    }
  });
}
