import 'package:flutter/material.dart';
import 'data/sqlite_pilot_store.dart';
import 'platform/cue_coordinator.dart';
import 'platform/device.dart';
import 'platform/voice_panel.dart';
import 'ui/pilot_home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final store = await SQLitePilotStore.open();
    const device = DeviceServices();
    final cues = CueCoordinator(store, device)..start();
    runApp(TimeManagementApp(store: store, device: device, cues: cues));
  } catch (error) {
    runApp(MaterialApp(
        home: Scaffold(
            body: Center(child: Text('Storage could not open: $error')))));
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) widget.cues.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.cues.dispose();
    super.dispose();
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
            onVoice: () {
              final context = navigator.currentContext;
              if (context == null) return;
              showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (context) =>
                      VoicePanel(store: widget.store, device: widget.device));
            }),
      );
}
