import 'package:flutter/material.dart';
import 'device.dart';

class DeviceSettings extends StatefulWidget {
  const DeviceSettings(
      {required this.device, this.cueStatus, this.onRefresh, super.key});
  final DeviceServices device;
  final String? Function()? cueStatus;
  final Future<void> Function()? onRefresh;

  @override
  State<DeviceSettings> createState() => _DeviceSettingsState();
}

class _DeviceSettingsState extends State<DeviceSettings>
    with WidgetsBindingObserver {
  late Future<Map<String, bool>> status;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    status = widget.device.capabilities();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      // The application lifecycle already reconciles cues; only re-read
      // capabilities here so permission dialogs immediately update this page.
      setState(() {
        status = widget.device.capabilities();
      });
    }
  }

  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await widget.onRefresh?.call();
    } finally {
      _refreshing = false;
      if (mounted) {
        setState(() {
          status = widget.device.capabilities();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Device permissions'), actions: [
        IconButton(
            onPressed: refresh,
            icon:
                const Icon(Icons.refresh, semanticLabel: 'Refresh permissions'),
            tooltip: 'Refresh')
      ]),
      body: FutureBuilder<Map<String, bool>>(
        future: status,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text('Device unavailable: ${snapshot.error}'));
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data!;
          return ListView(padding: const EdgeInsets.all(16), children: [
            _item('Notifications', data['notifications'],
                widget.device.requestNotifications),
            _item('Exact alarms', data['exactAlarms'],
                widget.device.requestExactAlarms),
            _item('Microphone', data['microphone'],
                widget.device.requestMicrophone),
            _item('On-device recognition', data['offlineRecognition'], null),
            _item('Offline speech output', data['offlineSpeech'], null),
            if (widget.cueStatus?.call() case final String warning)
              ListTile(
                  leading: const Icon(Icons.warning_amber),
                  title: Text(warning)),
            const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                    'Android may delay cues while the phone is deeply idle. Refresh permissions after changing device settings.'))
          ]);
        },
      ),
    );
  }

  Widget _item(
          String name, bool? available, Future<void> Function()? request) =>
      ListTile(
          title: Text(name),
          subtitle: Text(
              available == true ? 'Available' : 'Unavailable or not allowed'),
          trailing: request != null
              ? TextButton(
                  onPressed: () async {
                    await request();
                    if (mounted) refresh();
                  },
                  child: const Text('Configure'))
              : null);
}
