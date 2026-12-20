import 'dart:async';
import 'package:flutter/material.dart';
import 'data/sqlite_pilot_store.dart';
import 'platform/cue_coordinator.dart';
import 'platform/device.dart';
import 'platform/device_settings.dart';
import 'platform/voice_panel.dart';
import 'ui/pilot_home.dart';
import 'ui/planning_home.dart';
import 'ui/template_home.dart';
import 'ui/review_home.dart';
import 'ui/alarm_settings_home.dart';
import 'ui/backup_home.dart';
import 'domain/review.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final store = await SQLitePilotStore.open();
    final now = DateTime.now();
    await store.templates
        .materializeRecurrences(now, now.add(const Duration(days: 90)));
    const device = DeviceServices();
    final cues = CueCoordinator(store, device, alarms: store.alarms)..start();
    runApp(TimeManagementApp(store: store, device: device, cues: cues));
  } catch (error) {
    runApp(MaterialApp(
        home: Scaffold(
            body: Center(
                child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text(
            'Local storage could not open. Retry before using the application.'),
        const SizedBox(height: 12),
        FilledButton(onPressed: main, child: const Text('Retry'))
      ]),
    )))));
  }
}

class TimeManagementApp extends StatefulWidget {
  const TimeManagementApp(
      {required this.store,
      required this.device,
      required this.cues,
      super.key});
  final SQLitePilotStore store;
  final DeviceServices device;
  final CueCoordinator cues;

  @override
  State<TimeManagementApp> createState() => _TimeManagementAppState();
}

class _TimeManagementAppState extends State<TimeManagementApp>
    with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  StreamSubscription<void>? _reviewSubscription;
  final _prompted = <String>{};
  bool _reviewing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reviewSubscription = widget.store.changes.listen((_) => _checkDeviation());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) widget.cues.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.cues.dispose();
    _reviewSubscription?.cancel();
    super.dispose();
  }

  Future<void> _checkDeviation() async {
    if (_reviewing || !mounted) return;
    _reviewing = true;
    try {
      final settings = await widget.store.review.settings();
      if (settings.mode != DeviationMode.immediate) return;
      final pending = await widget.store.review
          .pending(widget.store, widget.store.planning);
      final fresh = pending
          .where((item) => !_prompted.contains(item.fingerprint))
          .toList();
      final context = navigator.currentState?.overlay?.context;
      if (context == null || !context.mounted || fresh.isEmpty) return;
      _prompted.addAll(fresh.map((item) => item.fingerprint));
      final open = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                title: const Text('Review a change of plan'),
                content: Text(
                    '${fresh.length} logged activity entries need your review. Check the intended work and record your reason.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Later')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Review')),
                ],
              ));
      if (open == true && mounted) {
        await navigator.currentState?.push(MaterialPageRoute<void>(
            builder: (_) => ReviewHome(
                store: widget.store.review,
                pilot: widget.store,
                planning: widget.store.planning)));
      }
    } catch (error) {
      debugPrint('Review could not refresh: ${error.runtimeType}');
    } finally {
      _reviewing = false;
    }
  }

  Future<bool> _hasDeviation() async {
    final settings = await widget.store.review.settings();
    if (settings.mode == DeviationMode.off) return false;
    return (await widget.store.review
            .pending(widget.store, widget.store.planning))
        .isNotEmpty;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        navigatorKey: navigator,
        title: 'Time Management',
        theme: ThemeData(
            useMaterial3: true,
            colorSchemeSeed: const Color(0xFF356B61),
            brightness: Brightness.light),
        darkTheme: ThemeData(
            useMaterial3: true,
            colorSchemeSeed: const Color(0xFF356B61),
            brightness: Brightness.dark),
        home: PilotHome(
            store: widget.store,
            onPlan: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => PlanningHome(
                    store: widget.store.planning, pilot: widget.store))),
            onTemplates: () => navigator.currentState?.push(
                MaterialPageRoute<void>(
                    builder: (_) => TemplateHome(
                        store: widget.store.templates, pilot: widget.store))),
            onDeviceSettings: () {
              navigator.currentState?.push(MaterialPageRoute<void>(
                  builder: (_) => DeviceSettings(
                      device: widget.device,
                      onRefresh: widget.cues.refresh,
                      cueStatus: () => widget.cues.lastError)));
            },
            onReview: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => ReviewHome(
                    store: widget.store.review,
                    pilot: widget.store,
                    planning: widget.store.planning))),
            onAlarms: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => AlarmSettingsHome(store: widget.store.alarms))),
            onBackup: () =>
                navigator.currentState?.push(MaterialPageRoute<void>(
                    builder: (_) => BackupHome(
                        store: widget.store.backup,
                        onRestored: () async {
                          _prompted.clear();
                          await widget.cues.refresh();
                        }))),
            onCheckIn: () => navigator.currentState?.push(
                MaterialPageRoute<void>(
                    builder: (_) => ConfigurableCheckInHome(
                        store: widget.store.alarms,
                        pilot: widget.store,
                        hasDeviation: _hasDeviation))),
            onVoice: () {
              final context = navigator.currentState?.overlay?.context;
              if (context == null) return;
              showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (context) => VoicePanel(
                      store: widget.store,
                      device: widget.device,
                      alarmSettings: widget.store.alarms,
                      preferences: widget.store.voicePreferences,
                      hasDeviation: _hasDeviation,
                      onFinishByHand: () => navigator.currentState?.push(
                          MaterialPageRoute<void>(
                              builder: (_) => ConfigurableCheckInHome(
                                  store: widget.store.alarms,
                                  pilot: widget.store,
                                  hasDeviation: _hasDeviation)))));
            }),
      );
}
