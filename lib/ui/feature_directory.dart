import 'package:flutter/material.dart';
import '../data/tracking_store.dart';
import '../domain/tracking.dart';

class FeatureLink {
  const FeatureLink(this.group, this.title, this.icon, this.open,
      {this.keywords = ''});
  final String group, title, keywords;
  final IconData icon;
  final VoidCallback open;
}

class FeatureDirectory extends StatefulWidget {
  const FeatureDirectory(
      {super.key,
      required this.title,
      required this.links,
      this.closeOnSelect = true});
  final String title;
  final List<FeatureLink> links;
  final bool closeOnSelect;
  @override
  State<FeatureDirectory> createState() => _FeatureDirectoryState();
}

class _FeatureDirectoryState extends State<FeatureDirectory> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final filtered = widget.links
        .where((link) => '${link.group} ${link.title} ${link.keywords}'
            .toLowerCase()
            .contains(_query.trim().toLowerCase()))
        .toList();
    final groups = filtered.map((link) => link.group).toSet();
    return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: Column(children: [
          Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                  decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      labelText: 'Search ${widget.title.toLowerCase()}'),
                  onChanged: (value) => setState(() => _query = value))),
          Expanded(
              child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                if (filtered.isEmpty) const Text('No matching features.'),
                for (final group in groups) ...[
                  Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 4),
                      child: Text(group,
                          style: Theme.of(context).textTheme.titleMedium)),
                  for (final link in filtered.where((l) => l.group == group))
                    ListTile(
                        leading: Icon(link.icon),
                        title: Text(link.title),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          if (widget.closeOnSelect) Navigator.pop(context);
                          link.open();
                        }),
                ],
              ])),
        ]));
  }
}

class TrackingSettingsHome extends StatefulWidget {
  const TrackingSettingsHome({super.key, required this.store});
  final TrackingStore store;
  @override
  State<TrackingSettingsHome> createState() => _TrackingSettingsHomeState();
}

class _TrackingSettingsHomeState extends State<TrackingSettingsHome> {
  TrackingPreferences? _prefs;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await widget.store.preferences();
      if (mounted) setState(() => _prefs = value);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _save(
      {TrackingDayMode? mode,
      bool? compact,
      int? interval,
      bool? reminders,
      bool? end}) async {
    final old = _prefs!;
    final prefs = TrackingPreferences(
        dayMode: mode ?? old.dayMode,
        compact: compact ?? old.compact,
        intervalMinutes: interval ?? old.intervalMinutes,
        reminderEnabled: reminders ?? old.reminderEnabled,
        defaultEndCurrent: end ?? old.defaultEndCurrent);
    try {
      await widget.store.savePreferences(prefs);
      if (mounted) setState(() => _prefs = prefs);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    return Scaffold(
        appBar: AppBar(title: const Text('Activity log settings')),
        body: prefs == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Text(_error!))
            : ListView(padding: const EdgeInsets.all(16), children: [
                Text('Day boundaries',
                    style: Theme.of(context).textTheme.titleLarge),
                RadioListTile<TrackingDayMode>(
                    value: TrackingDayMode.calendar,
                    groupValue: prefs.dayMode,
                    title: const Text('Calendar day'),
                    subtitle: const Text('Midnight to midnight'),
                    onChanged: (v) => _save(mode: v)),
                RadioListTile<TrackingDayMode>(
                    value: TrackingDayMode.waking,
                    groupValue: prefs.dayMode,
                    title: const Text('Waking day'),
                    subtitle: const Text(
                        'From wake-up to bedtime, even across midnight'),
                    onChanged: (v) => _save(mode: v)),
                const Divider(),
                Text('Timeline', style: Theme.of(context).textTheme.titleLarge),
                RadioListTile<bool>(
                    value: true,
                    groupValue: prefs.compact,
                    title: const Text('Compact timeline'),
                    subtitle: const Text(
                        'List activities at their start and end boundaries'),
                    onChanged: (v) => _save(compact: v)),
                RadioListTile<bool>(
                    value: false,
                    groupValue: prefs.compact,
                    title: const Text('Time-scaled timeline'),
                    subtitle: const Text('Longer activities occupy more space'),
                    onChanged: (v) => _save(compact: v)),
                ListTile(
                    title: const Text('Time grid interval'),
                    trailing: DropdownButton<int>(
                        value: prefs.intervalMinutes,
                        items: [5, 10, 15, 30, 60]
                            .map((v) => DropdownMenuItem(
                                value: v, child: Text('$v minutes')))
                            .toList(),
                        onChanged: (v) => _save(interval: v))),
                const Divider(),
                Text('Logging behavior',
                    style: Theme.of(context).textTheme.titleLarge),
                SwitchListTile(
                    value: prefs.defaultEndCurrent,
                    onChanged: (v) => _save(end: v),
                    title: const Text('End current activities by default'),
                    subtitle: const Text(
                        'Choose which activities to keep when starting another.')),
                SwitchListTile(
                    value: prefs.reminderEnabled,
                    onChanged: (v) => _save(reminders: v),
                    title: const Text('Remind me to finish quick captures'),
                    subtitle: const Text(
                        'Prompt for unlinked activities during the day and at transitions.')),
                if (_error != null)
                  Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ]));
  }
}
