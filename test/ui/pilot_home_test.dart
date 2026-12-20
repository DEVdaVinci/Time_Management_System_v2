import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_management_system/domain/pilot_store.dart' hide Row;
import 'package:time_management_system/domain/review.dart';
import 'package:time_management_system/ui/pilot_home.dart';

class MemoryPilotStore implements PilotStore {
  final _changes = StreamController<void>.broadcast();
  final taskRows = <String, PilotTask>{};
  final captureRows = <String, PilotCapture>{};
  final blockRows = <String, PilotBlock>{};
  final logRows = <String, PilotLog>{};
  final sessionRows = <String, PilotSession>{};
  final checkInRows = <String, PilotCheckIn>{};
  final reminderRows = <String, PilotReminder>{};

  @override
  Stream<void> get changes => _changes.stream;
  Future<void> dispose() => _changes.close();
  Future<void> _put<T>(Map<String, T> table, String id, T value) async {
    table[id] = value;
    _changes.add(null);
  }

  @override
  Future<List<PilotTask>> tasks() async => taskRows.values.toList();
  @override
  Future<List<PilotCapture>> captures() async => captureRows.values.toList();
  @override
  Future<List<PilotBlock>> blocks() async => blockRows.values.toList();
  @override
  Future<List<PilotLog>> logs() async => logRows.values.toList();
  @override
  Future<List<PilotSession>> sessions() async => sessionRows.values.toList();
  @override
  Future<List<PilotCheckIn>> checkIns() async => checkInRows.values.toList();
  @override
  Future<List<PilotReminder>> reminders() async => reminderRows.values.toList();
  @override
  Future<void> saveTask(PilotTask value) => _put(taskRows, value.id, value);
  @override
  Future<void> saveCapture(PilotCapture value) =>
      _put(captureRows, value.id, value);
  @override
  Future<void> saveBlock(PilotBlock value) => _put(blockRows, value.id, value);
  @override
  Future<void> saveLog(PilotLog value) => _put(logRows, value.id, value);
  @override
  Future<void> saveSession(PilotSession value) =>
      _put(sessionRows, value.id, value);
  @override
  Future<void> saveCheckIn(PilotCheckIn value) =>
      _put(checkInRows, value.id, value);
  @override
  Future<void> saveReminder(PilotReminder value) =>
      _put(reminderRows, value.id, value);
  PilotSession? get openSession =>
      sessionRows.values.where((item) => item.endedAt == null).firstOrNull;
  @override
  Future<void> startSession(PilotSession item) async {
    final previous = openSession;
    await stopSession(item.startedAt);
    final resume = item.mode == 'break'
        ? (item.resumeTaskId ??
            (previous?.mode == 'break'
                ? previous?.resumeTaskId
                : previous?.taskId))
        : item.resumeTaskId;
    await saveSession(PilotSession(
        id: item.id,
        taskId: item.taskId,
        startedAt: item.startedAt,
        endedAt: item.endedAt,
        mode: item.mode,
        plannedEnd: item.plannedEnd,
        resumeTaskId: resume));
  }

  @override
  Future<void> stopSession(DateTime at) async {
    final item = openSession;
    if (item != null) {
      await saveSession(PilotSession(
          id: item.id,
          taskId: item.taskId,
          startedAt: item.startedAt,
          endedAt: at,
          mode: item.mode,
          plannedEnd: item.plannedEnd,
          resumeTaskId: item.resumeTaskId));
    }
  }

  @override
  Future<void> convertCapture(String captureId, PilotTask task) async {
    final capture = captureRows[captureId]!;
    taskRows[task.id] = task;
    captureRows[captureId] = PilotCapture(
        id: capture.id,
        title: capture.title,
        createdAt: capture.createdAt,
        taskId: task.id);
    _changes.add(null);
  }
}

Future<void> pumpShell(WidgetTester tester, MemoryPilotStore store,
    {Future<ReviewSettings> Function()? loadReviewSettings}) async {
  // Use a typical small screen, with sufficient height for scrollable forms.
  await tester.binding.setSurfaceSize(const Size(412, 840));
  await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: PilotHome(store: store, loadReviewSettings: loadReviewSettings)));
  await tester.pumpAndSettle();
}

Future<void> closeShell(WidgetTester tester, MemoryPilotStore store) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await store.dispose();
  await tester.binding.setSurfaceSize(null);
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.pump();
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await tester.pumpAndSettle();
}

Future<void> nav(WidgetTester tester, String title) async {
  final label = find.descendant(
      of: find.byType(NavigationBar), matching: find.text(title));
  await tapVisible(tester, label);
}

Finder field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label);

// Material date/time pickers carry a prefilled date/time. Retain it for this
// test so we exercise the complete actual-log editor's save path.
Future<void> confirmPicker(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tapVisible(tester, find.text('OK'));
}

void main() {
  testWidgets('retain a title-only task as a draft', (tester) async {
    final store = MemoryPilotStore();
    await pumpShell(tester, store);
    try {
      await nav(tester, 'Tasks');
      await tapVisible(tester, find.text('New task'));
      await tester.enterText(field('Title'), 'Plan next quarter');
      await tapVisible(tester, find.text('Save'));
      expect(store.taskRows.values.single.steps, isEmpty);
      expect(find.text('Draft · add actions'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });

  testWidgets(
      'approved break activity is separate from the retained work target',
      (tester) async {
    final store = MemoryPilotStore();
    await store.saveTask(const PilotTask(id: 'reading', title: 'Reading'));
    await store.saveTask(const PilotTask(id: 'water', title: 'Drink water'));
    await store.saveTask(const PilotTask(
        id: 'walk', title: 'Take a walk', category: 'Recovery'));
    await store
        .saveTask(const PilotTask(id: 'other', title: 'Unapproved activity'));
    await pumpShell(tester, store,
        loadReviewSettings: () async => const ReviewSettings(
            breakTaskIds: ['water'], breakCategories: ['Recovery']));
    try {
      await tapVisible(tester, find.text('Start work'));
      await tapVisible(tester, find.text('Reading'));
      await tapVisible(tester, find.text('Break'));
      await tapVisible(tester, find.text('15 minutes'));
      expect(find.text('Drink water'), findsOneWidget);
      expect(find.text('Take a walk'), findsOneWidget);
      expect(find.text('Unapproved activity'), findsNothing);
      await tapVisible(tester, find.text('Take a walk'));
      expect(store.openSession?.taskId, 'walk');
      expect(store.openSession?.resumeTaskId, 'reading');
      expect(find.text('Resume: Reading'), findsOneWidget);
      await tapVisible(tester, find.text('Resume work'));
      expect(store.openSession?.taskId, 'reading');
      await tapVisible(tester, find.text('Break'));
      await tapVisible(tester, find.text('5 minutes'));
      await tapVisible(tester, find.text('Drink water'));
      await tapVisible(tester, find.text('Stop'));
      final activity = tester.widget<TextField>(field('Activity'));
      expect(activity.controller?.text, 'Drink water');
      await tapVisible(tester, find.text('Cancel'));
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });
  testWidgets(
      'create a direct-action task, filter, complete, reopen, and capture a distraction',
      (tester) async {
    final store = MemoryPilotStore();
    await pumpShell(tester, store);
    try {
      expect(find.text('Save for later').hitTestable(), findsOneWidget);
      expect(find.text('Log time').hitTestable(), findsOneWidget);
      await nav(tester, 'Tasks');
      await tapVisible(tester, find.text('New task'));
      await tester.enterText(field('Title'), 'Read a chapter');
      await tester.enterText(field('Action to perform'), 'Read pages 1 to 8');
      await tester.enterText(field('Category'), 'Study');
      await tapVisible(tester, find.text('Save'));
      expect(store.taskRows.values.single.title, 'Read a chapter');
      expect(
          store.taskRows.values.single.steps.single.title, 'Read pages 1 to 8');
      expect(find.text('Read a chapter'), findsOneWidget);
      await tapVisible(tester, find.byType(Checkbox));
      expect(store.taskRows.values.single.completed, true);
      expect(find.text('Read a chapter'), findsNothing);
      await tapVisible(tester, find.text('Completed'));
      expect(find.text('Read a chapter'), findsOneWidget);
      await tapVisible(tester, find.byType(Checkbox));
      expect(store.taskRows.values.single.completed, false);
      await nav(tester, 'Today');
      await tapVisible(tester, find.text('Save for later'));
      await tester.enterText(field('Idea'), 'Look up a song later');
      await tapVisible(tester, find.text('Save'));
      expect(store.captureRows.values.single.title, 'Look up a song later');
      await nav(tester, 'Tasks');
      await tapVisible(tester, find.text('Inbox'));
      expect(find.text('Look up a song later'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });

  testWidgets('start active work, take a timed break and resume the same task',
      (tester) async {
    final store = MemoryPilotStore();
    await store.saveTask(const PilotTask(id: 'reading', title: 'Reading'));
    await pumpShell(tester, store);
    try {
      await tapVisible(tester, find.text('Start work'));
      await tapVisible(tester, find.text('Reading'));
      expect(store.openSession?.taskId, 'reading');
      expect(store.openSession?.mode, 'active');
      await tapVisible(tester, find.text('Break'));
      await tapVisible(tester, find.text('15 minutes'));
      expect(store.openSession?.mode, 'break');
      expect(
          store.openSession?.plannedEnd
              ?.difference(store.openSession!.startedAt),
          const Duration(minutes: 15));
      expect(store.openSession?.resumeTaskId, 'reading');
      await tapVisible(tester, find.text('Resume work'));
      expect(store.openSession?.mode, 'active');
      expect(store.openSession?.taskId, 'reading');
      expect(
          store.sessionRows.values.where((item) => item.endedAt == null).length,
          1);
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });

  testWidgets(
      'calendar views share a saved block, and log editing persists notes',
      (tester) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 10);
    final end = start.add(const Duration(minutes: 30));
    final store = MemoryPilotStore();
    await store.saveTask(const PilotTask(id: 'study', title: 'Study'));
    await store.saveBlock(
        PilotBlock(id: 'scheduled', taskId: 'study', start: start, end: end));
    await store.saveLog(PilotLog(
        id: 'observed',
        taskId: 'study',
        title: 'Study log',
        start: start,
        end: end));
    await pumpShell(tester, store);
    try {
      await nav(tester, 'Calendar');
      await tapVisible(tester, find.text('Week'));
      await tapVisible(tester, find.text('Month'));
      expect(store.blockRows.values.single.id, 'scheduled');
      expect(find.text('Study'), findsOneWidget);
      await nav(tester, 'Log');
      await tapVisible(tester, find.text('Study log'));
      await tester.enterText(field('Notes'), 'Finished chapter');
      await tapVisible(tester, find.text('Save'));
      for (var i = 0; i < 4; i++) {
        await confirmPicker(tester);
      }
      expect(store.logRows.values.single.notes, 'Finished chapter');
      expect(store.logRows.values.single.start, start);
      expect(store.logRows.values.single.end, end);
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });
  testWidgets(
      'uncertain duration log retains correlated endpoints and session when editing notes',
      (tester) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, 10, 5, 12);
    final end = start.add(const Duration(seconds: 925));
    final latestStart = start.add(const Duration(minutes: 5));
    final latestEnd = end.add(const Duration(minutes: 5));
    final store = MemoryPilotStore();
    await store.saveTask(const PilotTask(id: 'study', title: 'Study'));
    await store.saveLog(PilotLog(
        id: 'approximate',
        taskId: 'study',
        title: 'Approximate study',
        start: start,
        end: end,
        latestStart: latestStart,
        latestEnd: latestEnd,
        fixedDurationSeconds: 925,
        sessionId: 'session'));
    await pumpShell(tester, store);
    try {
      await nav(tester, 'Log');
      expect(find.text('1 approximate entries excluded from exact totals.'),
          findsOneWidget);
      await tapVisible(tester, find.text('Approximate study'));
      expect(find.text('Duration + start'), findsOneWidget);
      await tester.enterText(field('Notes'), 'Updated note');
      await tapVisible(tester, find.text('Save'));
      for (var i = 0; i < 4; i++) {
        await confirmPicker(tester);
      }
      final saved = store.logRows.values.single;
      expect(saved.notes, 'Updated note');
      expect(saved.taskId, 'study');
      expect(saved.sessionId, 'session');
      expect(saved.fixedDurationSeconds, 925);
      expect(saved.start, start);
      expect(saved.end, end);
      expect(saved.latestStart, latestStart);
      expect(saved.latestEnd, latestEnd);
      expect(tester.takeException(), isNull);
    } finally {
      await closeShell(tester, store);
    }
  });
}
