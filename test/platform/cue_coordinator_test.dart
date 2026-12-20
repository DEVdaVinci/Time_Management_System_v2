import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/data/alarm_settings_store.dart';
import 'package:time_management_system/domain/alarm_settings.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/platform/cue_coordinator.dart';
import 'package:time_management_system/platform/device.dart';

class _Pilot implements PilotStore {
  final controller = StreamController<void>.broadcast();
  List<PilotReminder> reminderRows = [];
  List<PilotSession> sessionRows = [];
  @override
  Stream<void> get changes => controller.stream;
  @override
  Future<List<PilotReminder>> reminders() async => [...reminderRows];
  @override
  Future<List<PilotSession>> sessions() async => [...sessionRows];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Rules implements AlarmSettingsStore {
  List<AlarmRule> rows = [];
  @override
  Future<List<AlarmRule>> rules() async => [...rows];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

typedef _Cue = ({
  DateTime at,
  String message,
  String sound,
  bool spoken,
  bool opensCheckIn,
  int priority,
  Duration? repeat
});

class _Device extends DeviceServices {
  final pending = <int, _Cue>{};
  final canceled = <int>[];
  final calls = <int>[];
  bool exact = true;
  bool fail = false;
  @override
  Future<List<int>> pendingCueIds() async => pending.keys.toList();
  @override
  Future<bool> scheduleCue(
    int id,
    DateTime time,
    String message, {
    String sound = 'default',
    bool spoken = false,
    bool opensCheckIn = false,
    int priority = 1,
    Duration? repeat,
  }) async {
    calls.add(id);
    if (fail) throw StateError('Scheduling denied');
    pending[id] = (
      at: time,
      message: message,
      sound: sound,
      spoken: spoken,
      opensCheckIn: opensCheckIn,
      priority: priority,
      repeat: repeat
    );
    return exact;
  }

  @override
  Future<void> cancelCue(int id) async {
    canceled.add(id);
    pending.remove(id);
  }
}

void main() {
  late _Pilot store;
  late _Device device;
  late _Rules rules;
  late CueCoordinator cues;
  setUp(() {
    store = _Pilot();
    device = _Device();
    rules = _Rules();
    cues = CueCoordinator(store, device, alarms: rules);
  });
  tearDown(() async {
    await cues.dispose();
    await store.controller.close();
  });

  test('native recurrence uses one stable ID and interval anchored to original',
      () async {
    final anchor = DateTime.now().subtract(const Duration(minutes: 38));
    store.reminderRows = [
      PilotReminder(
          id: 'reminder', title: 'Check', dueAt: anchor, intervalMinutes: 10)
    ];
    rules.rows = [
      AlarmRule(
          id: 'preset',
          title: 'Focus',
          kind: AlarmKind.interval,
          anchor: anchor,
          opensCheckIn: true,
          delaySeconds: 300)
    ];
    await cues.refresh();
    expect(device.pending.length, 2);
    final first = Map<int, _Cue>.of(device.pending);
    final reminder = first.values.singleWhere((c) => c.message == 'Check');
    final preset = first.values.singleWhere((c) => c.message == 'Focus');
    expect(reminder.repeat, const Duration(minutes: 10));
    expect(preset.repeat, const Duration(minutes: 5));
    expect(preset.opensCheckIn, isTrue);
    expect(reminder.opensCheckIn, isFalse);
    expect(reminder.at.difference(anchor), const Duration(minutes: 40));
    expect(preset.at.difference(anchor), const Duration(minutes: 40));
    await cues.refresh();
    expect(device.pending.keys.toSet(), first.keys.toSet());
    expect(device.canceled, isEmpty);
    store.reminderRows = [
      PilotReminder(
          id: 'reminder',
          title: 'Check',
          dueAt: anchor,
          intervalMinutes: 10,
          enabled: false)
    ];
    rules.rows = [rules.rows.single.withEnabled(false)];
    await cues.refresh();
    expect(device.pending, isEmpty);
    expect(device.canceled.toSet(), first.keys.toSet());
  });

  test(
      'intermediate and end break cues have distinct priority and are canceled early',
      () async {
    final now = DateTime.now();
    final end = now.add(const Duration(minutes: 20));
    store.sessionRows = [
      PilotSession(id: 'break', mode: 'break', startedAt: now, plannedEnd: end)
    ];
    rules.rows = [
      AlarmRule(
          id: 'mid',
          title: 'Halfway',
          kind: AlarmKind.fraction,
          anchor: now,
          fractionPercent: 50,
          sound: 'chime',
          spoken: true),
      AlarmRule(
          id: 'finish',
          title: 'Return',
          kind: AlarmKind.fraction,
          anchor: now,
          opensCheckIn: true,
          fractionPercent: 100),
    ];
    await cues.refresh();
    expect(device.pending.length,
        2); // Explicit end rule suppresses default end cue.
    final mid =
        device.pending.values.singleWhere((c) => c.message == 'Halfway');
    final finish =
        device.pending.values.singleWhere((c) => c.message == 'Return');
    expect(mid.priority, 0);
    expect(mid.at, now.add(const Duration(minutes: 10)));
    expect(mid.repeat, isNull);
    expect(mid.spoken, isTrue);
    expect(mid.sound, 'chime');
    expect(finish.priority, 2);
    expect(mid.opensCheckIn, isFalse);
    expect(finish.opensCheckIn, isTrue);
    expect(finish.at, end);
    final ids = device.pending.keys.toSet();
    store.sessionRows = [
      PilotSession(
          id: 'break',
          mode: 'break',
          startedAt: now,
          plannedEnd: end,
          endedAt: now.add(const Duration(minutes: 1)))
    ];
    await cues.refresh();
    expect(device.pending, isEmpty);
    expect(device.canceled.toSet(), ids);
  });

  test(
      'default break end cue survives queue reconciliation and removes stale native IDs',
      () async {
    final now = DateTime.now();
    final end = now.add(const Duration(minutes: 10));
    store.sessionRows = [
      PilotSession(id: 'b', mode: 'break', startedAt: now, plannedEnd: end)
    ];
    device.pending[42] = (
      at: end,
      message: 'Stale',
      sound: 'default',
      spoken: false,
      opensCheckIn: false,
      priority: 1,
      repeat: null
    );
    await cues.refresh();
    expect(device.canceled, [42]);
    expect(device.pending.values.single.priority, 2);
    expect(device.pending.values.single.at, end);
  });

  test(
      'inexact and failed scheduling surface status and subsequent success clears it',
      () async {
    store.reminderRows = [
      PilotReminder(
          id: 'cue',
          title: 'Check',
          dueAt: DateTime.now().add(const Duration(minutes: 5)))
    ];
    device.exact = false;
    await cues.refresh();
    expect(cues.lastError, contains('approximate'));
    device.exact = true;
    device.fail = true;
    await cues.refresh();
    expect(cues.lastError, contains('could not be scheduled'));
    device.fail = false;
    await cues.refresh();
    expect(cues.lastError, isNull);
  });
}
