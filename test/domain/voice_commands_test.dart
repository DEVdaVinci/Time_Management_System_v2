import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:time_management_system/data/sqlite_pilot_store.dart';
import 'package:time_management_system/domain/voice_commands.dart';

void main() {
  late SQLitePilotStore store;
  late VoiceCommands commands;
  final now = DateTime(2026, 12, 19, 9);

  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    store = await SQLitePilotStore.open(path: inMemoryDatabasePath);
    commands =
        VoiceCommands(store, clock: () => now, alarmSettings: store.alarms);
  });

  tearDown(() => store.close());

  test('task follow-up, scheduling, logging, reminder and next task', () async {
    expect(
        await commands.submit('Create task Read biology'), contains('action'));
    expect(await commands.submit('Read chapter one'), contains('created'));
    final task = (await store.tasks()).single;
    expect(task.steps.single.title, 'Read chapter one');
    expect(
        await commands
            .submit('Schedule Read biology tomorrow at 9 AM for 30 minutes'),
        contains('Scheduled'));
    expect((await store.blocks()).single.taskId, task.id);
    expect(await commands.submit('Log Read biology for 15 minutes'),
        contains('Logged'));
    expect((await store.logs()).single.start,
        now.subtract(const Duration(minutes: 15)));
    expect(await commands.submit('Remind me to stretch in 10 minutes'),
        contains('Reminder saved'));
    expect((await store.reminders()).single.dueAt,
        now.add(const Duration(minutes: 10)));
    expect(await commands.submit("What's next"), contains('Read biology'));
  });

  test('cancel before commit and reject an ambiguous time', () async {
    await commands.submit('Create task Study');
    expect(await commands.submit('Cancel'), 'Canceled.');
    expect(await store.tasks(), isEmpty);
    expect(VoiceCommands.parseTime('9'), isNull);
    expect(VoiceCommands.parseTime('noon'), (12, 0));
    expect(VoiceCommands.parseMinutes('2 hours'), 120);
  });

  test('configured voice check-in persists intermediate answers', () async {
    expect(await commands.submit('check in'), contains('done'));
    expect(await commands.submit('Read biology'), contains('next'));
    expect((await store.alarms.pending())!.answers['activity'], 'Read biology');
    expect(await commands.submit('Study again'), contains('Physical'));
    expect(await commands.submit('8'), contains('Mental'));
    expect(await commands.submit('skip'), contains('Stress'));
    expect(await commands.submit('3'), contains('saved'));
    expect((await store.checkIns()).single.physicalEnergy, 8);
    expect(await store.alarms.pending(), isNull);
  });

  test('voice asks to resolve an ambiguous or nonexistent local time',
      () async {
    final zoned =
        VoiceCommands(store, clock: () => now, zoneId: 'America/Chicago');
    await zoned.submit('Create task Study');
    await zoned.submit('Read the chapter');
    expect(
        await zoned
            .submit('Schedule Study 2027-03-14 at 2:30 AM for 20 minutes'),
        contains('does not exist'));
    expect(await zoned.submit('3:30 AM'), contains('Scheduled'));
    expect(
        await zoned
            .submit('Schedule Study 2027-11-07 at 1:30 AM for 20 minutes'),
        contains('occurs twice'));
    expect(await zoned.submit('later'), contains('Scheduled'));
    final blocks = await store.blocks();
    expect(blocks.last.start.toUtc(), DateTime.utc(2027, 11, 7, 7, 30));
    expect(blocks.last.zoneId, 'America/Chicago');
  });
}
