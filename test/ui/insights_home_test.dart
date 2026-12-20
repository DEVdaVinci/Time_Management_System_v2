import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/insights.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/ui/insights_home.dart';

void main() {
  testWidgets('insights supports compatible metric groups and CSV export',
      (tester) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final now = DateTime.now();
    final store = (await tester.runAsync(() async {
      final store = await SQLitePilotStore.open(path: inMemoryDatabasePath);
      await store.saveLog(PilotLog(
          id: 'log',
          title: 'Walk',
          start: now.subtract(const Duration(hours: 1)),
          end: now));
      return store;
    }))!;
    const channel = MethodChannel('tms/backup');
    MethodCall? exported;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      exported = call;
      return true;
    });
    await tester.binding.setSurfaceSize(const Size(412, 840));
    try {
      await tester.pumpWidget(MaterialApp(
          home: InsightsHome(
              store: store.review, pilot: store, planning: store.planning)));
      for (var i = 0;
          i < 20 && find.text('Activity outcomes').evaluate().isEmpty;
          i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Activity outcomes'), findsOneWidget);
      final metric = find.byType(DropdownButtonFormField<InsightMetric>);
      await tester.scrollUntilVisible(metric, 400);
      await tester.tap(metric);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Physical energy').last);
      await tester.pumpAndSettle();
      final group = tester.widget<DropdownButtonFormField<InsightGrouping>>(
          find.byType(DropdownButtonFormField<InsightGrouping>));
      expect(group.initialValue, InsightGrouping.day);
      expect(find.text('Physical energy by day'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Export CSV'), 250);
      await tester.tap(find.text('Export CSV'));
      await tester.pumpAndSettle();
      expect(exported?.method, 'writeExport');
      expect((exported?.arguments as Map)['mimeType'], 'text/csv');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await tester.runAsync(store.close);
      await tester.binding.setSurfaceSize(null);
    }
  });
}
