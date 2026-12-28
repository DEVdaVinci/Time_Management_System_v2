import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/main.dart';
import 'package:time_management_system/platform/cue_coordinator.dart';
import 'package:time_management_system/platform/device.dart';
import 'package:time_management_system/platform/device_settings.dart';
import 'package:time_management_system/platform/voice_panel.dart';
import 'package:time_management_system/ui/planning_home.dart';
import 'package:time_management_system/ui/template_home.dart';
import 'package:time_management_system/ui/review_home.dart';
import 'package:time_management_system/ui/alarm_settings_home.dart';

void main() {
  testWidgets(
      'root connects planning, templates and configurable check-in routes',
      (tester) async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final store = await tester
        .runAsync(() => SQLitePilotStore.open(path: inMemoryDatabasePath));
    const device = DeviceServices();
    final cues = CueCoordinator(store!, device);
    await tester.binding.setSurfaceSize(const Size(412, 840));
    try {
      await tester.pumpWidget(
          TimeManagementApp(store: store, device: device, cues: cues));
      // SQLite FFI completes on the real event loop. Wait for the shell
      // to be ready even on a busy runner instead of assuming a fixed delay.
      final ready = find.byType(NavigationBar);
      for (var pass = 0; pass < 80 && ready.evaluate().isEmpty; pass++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(ready, findsOneWidget);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('Life plan and goals'));
      await tester.pump();
      await tester.tap(find.byTooltip('Life plan and goals'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PlanningHome), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Calendar')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Schedule templates'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TemplateHome), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Daily review and break list'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(ReviewHome), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alarm and check-in presets'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(AlarmSettingsHome), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Alarm and microphone permissions'));
      await tester.pump();
      await tester.tap(find.text('Alarm and microphone permissions'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(DeviceSettings), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(NavigationBar), matching: find.text('Today')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Check in'));
      await tester.pump();
      await tester.tap(find.text('Check in'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(ConfigurableCheckInHome), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Voice'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(VoicePanel), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(() => store.close());
      await tester.binding.setSurfaceSize(null);
    }
  });
}
