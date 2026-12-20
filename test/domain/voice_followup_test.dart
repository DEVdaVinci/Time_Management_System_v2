import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart';
import 'package:time_management_system/domain/voice_commands.dart';

class VoiceTestStore implements PilotStore {
  final savedBlocks = <PilotBlock>[];
  final taskList = <PilotTask>[
    const PilotTask(id: 'first', title: 'Reading', category: 'School'),
    const PilotTask(id: 'second', title: 'Reading', category: 'Personal'),
  ];
  @override
  Future<List<PilotTask>> tasks() async => taskList;
  @override
  Future<List<PilotBlock>> blocks() async => savedBlocks;
  @override
  Future<void> saveBlock(PilotBlock value) async {
    savedBlocks.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('spoken duration and time parsing normalize common numbers and meridiem',
      () {
    expect(VoiceCommands.parseMinutes('forty-five minutes'), 45);
    expect(VoiceCommands.parseMinutes('two hours'), 120);
    expect(VoiceCommands.parseTime('nine thirty p.m.'), (21, 30));
    expect(VoiceCommands.parseTime('nine'), isNull);
  });
  test(
      'ambiguous task and time are resolved using numbered selection and a meridiem reply',
      () async {
    final store = VoiceTestStore();
    final commands =
        VoiceCommands(store, clock: () => DateTime(2026, 12, 21, 8));
    expect(
        await commands
            .submit('schedule Reading tomorrow at nine for forty-five minutes'),
        contains('1.'));
    expect(await commands.submit('two'), contains('AM or PM'));
    expect(await commands.submit('AM'), contains('Scheduled'));
    expect(store.savedBlocks.single.taskId, 'second');
    expect(store.savedBlocks.single.start, DateTime(2026, 12, 22, 9));
    expect(store.savedBlocks.single.end, DateTime(2026, 12, 22, 9, 45));
    expect(commands.pending, false);
  });
  test(
      'readback returns all simultaneous next blocks and flexible current intervals',
      () async {
    final store = VoiceTestStore();
    final at = DateTime(2026, 12, 21, 8);
    store.savedBlocks.addAll([
      PilotBlock(
          id: 'a',
          taskId: 'first',
          start: at.add(const Duration(hours: 1)),
          end: at.add(const Duration(hours: 2))),
      PilotBlock(
          id: 'b',
          taskId: 'second',
          start: at.add(const Duration(hours: 1)),
          end: at.add(const Duration(hours: 3))),
      PilotBlock(
          id: 'flex',
          taskId: 'first',
          start: at.subtract(const Duration(hours: 2)),
          end: at.subtract(const Duration(minutes: 5)),
          latestEnd: at.add(const Duration(minutes: 15))),
    ]);
    final commands = VoiceCommands(store, clock: () => at);
    expect((await commands.submit("what's next")).split('Reading').length, 3);
    expect(await commands.submit('what should i be doing now'),
        contains('Reading'));
  });
}
