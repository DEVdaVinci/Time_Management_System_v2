import 'dart:async';
import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as zones;
import 'data/sqlite_pilot_store.dart';
import 'data/appearance_store.dart';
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
import 'ui/appearance.dart';
import 'ui/organization_home.dart';
import 'ui/insights_home.dart';
import 'domain/insights.dart';
import 'domain/review.dart';
import 'domain/pilot_store.dart' hide Row;
import 'domain/calendar_time.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initializeCalendarTime();
  try {
    final store = await SQLitePilotStore.open();
    final now = DateTime.now();
    final timeIssues = await store.templates
        .materializeRecurrences(now, now.add(const Duration(days: 90)));
    const device = DeviceServices();
    String? zoneId;
    try {
      zoneId = await device.timeZone();
      if (zoneId != null) zones.getLocation(zoneId);
    } catch (_) {
      zoneId = null;
      // Typed local scheduling remains usable on platforms without the channel.
    }
    final cues = CueCoordinator(store, device,
        alarms: store.alarms, tracking: store.tracking)
      ..start();
    final appearance = await store.appearance.load();
    runApp(TimeManagementApp(
        store: store,
        device: device,
        cues: cues,
        zoneId: zoneId,
        initialTimeIssues: timeIssues,
        initialAppearance: appearance));
  } catch (error) {
    runApp(const MaterialApp(
        home: Scaffold(
            body: Center(
                child: Padding(
      padding: EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            'Local storage could not open. Retry before using the application.'),
        SizedBox(height: 12),
        FilledButton(onPressed: main, child: Text('Retry'))
      ]),
    )))));
  }
}

class TimeManagementApp extends StatefulWidget {
  const TimeManagementApp(
      {required this.store,
      required this.device,
      required this.cues,
      this.zoneId,
      this.initialTimeIssues = const [],
      this.initialAppearance = const AppearancePreferences(),
      super.key});
  final SQLitePilotStore store;
  final DeviceServices device;
  final CueCoordinator cues;
  final String? zoneId;
  final List<WallTimeException> initialTimeIssues;
  final AppearancePreferences initialAppearance;

  @override
  State<TimeManagementApp> createState() => _TimeManagementAppState();
}

class _TimeManagementAppState extends State<TimeManagementApp>
    with WidgetsBindingObserver {
  final navigator = GlobalKey<NavigatorState>();
  late String? _currentZoneId = widget.zoneId;
  StreamSubscription<String?>? _reviewSubscription;
  final _prompted = <String>{};
  final _queuedReviewIds = <String>{};
  bool _queuedFullReview = false;
  bool _reviewing = false;
  bool _checkInOpen = false;
  late AppearancePreferences _appearance = widget.initialAppearance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reviewSubscription = widget.store.logChanges.listen(_queueDeviation);
    _reloadAppearance();
    widget.device.setCheckInRequestHandler(_consumeCheckInRequest);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _consumeCheckInRequest());
    if (widget.initialTimeIssues.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final routeContext = navigator.currentState?.overlay?.context;
        if (!mounted || routeContext == null) return;
        showDialog<void>(
            context: routeContext,
            builder: (context) => AlertDialog(
                  title: const Text('Review recurring schedule times'),
                  content: SingleChildScrollView(
                      child: Text(widget.initialTimeIssues
                          .map((e) => e.toString())
                          .join('\n'))),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('OK'))
                  ],
                ));
      });
    }
  }

  Future<void> _reloadAppearance() async {
    try {
      final value = await widget.store.appearance.load();
      if (mounted) setState(() => _appearance = value);
    } catch (_) {
      // The already selected or default theme remains usable.
    }
  }

  Future<void> _saveAppearance(AppearancePreferences preferences) async {
    await widget.store.appearance.save(preferences);
    if (mounted) setState(() => _appearance = preferences);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _consumeCheckInRequest();
      _resume();
    }
  }

  Future<void> _consumeCheckInRequest() async {
    if (!mounted || navigator.currentState == null) return;
    try {
      final pending = await widget.device.consumePendingCheckIn();
      if (pending && mounted) await _openCheckIn();
    } catch (_) {
      // Manual check-in remains available when the device channel is absent.
    }
  }

  Future<void> _openCheckIn() async {
    final nav = navigator.currentState;
    if (!mounted || nav == null || _checkInOpen) return;
    _checkInOpen = true;
    try {
      await nav.push(MaterialPageRoute<void>(
          builder: (_) => ConfigurableCheckInHome(
              store: widget.store.alarms,
              pilot: widget.store,
              hasDeviation: _hasDeviation)));
    } finally {
      _checkInOpen = false;
    }
  }

  Future<void> _resume() async {
    try {
      final current = await widget.device.timeZone();
      if (current != null) zones.getLocation(current);
      if (mounted && current != _currentZoneId) {
        setState(() => _currentZoneId = current);
      }
    } catch (_) {
      // Preserve the last validated device zone.
    }
    try {
      final now = DateTime.now();
      await widget.store.templates
          .materializeRecurrences(now, now.add(const Duration(days: 90)));
    } catch (_) {
      // The saved rules remain available in Templates for correction.
    }
    await widget.cues.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.device.setCheckInRequestHandler(null);
    widget.cues.dispose();
    _reviewSubscription?.cancel();
    super.dispose();
  }

  void _queueDeviation(String? logId) {
    if (logId == null) {
      _queuedFullReview = true;
    } else {
      _queuedReviewIds.add(logId);
    }
    _checkDeviation();
  }

  Future<void> _checkDeviation() async {
    if (_reviewing || !mounted) return;
    _reviewing = true;
    final logIds = _queuedFullReview ? null : _queuedReviewIds.toSet();
    _queuedFullReview = false;
    _queuedReviewIds.clear();
    try {
      final settings = await widget.store.review.settings();
      if (settings.mode != DeviationMode.immediate) return;
      final pending = await widget.store.review
          .pending(widget.store, widget.store.planning, logIds: logIds);
      final fresh = pending
          .where((item) => !_prompted.contains(item.fingerprint))
          .toList();
      if (fresh.isEmpty) return;
      final intendedIds = fresh
          .expand((item) => item.segments
              .where((segment) => segment.needsReview)
              .expand((segment) => segment.blockIds))
          .toSet();
      final blocks = (await widget.store.blocks())
          .where((block) => intendedIds.contains(block.id))
          .toList();
      final tasks = await widget.store.tasks();
      final intended = tasks
          .where((task) => blocks.any((block) => block.taskId == task.id))
          .toList();
      final resumable = intended
          .where((task) => !task.archived && !task.effectiveCompleted)
          .toList();
      final context = navigator.currentState?.overlay?.context;
      if (context == null || !context.mounted) return;
      _prompted.addAll(fresh.map((item) => item.fingerprint));
      var reason = '';
      final action = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
                title: const Text('Review a change of plan'),
                content: SingleChildScrollView(
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(
                          '${fresh.length} logged activity entries need your review. Check the intended work and record your reason.'),
                      for (final task in intended)
                        ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(task.title),
                            subtitle: task.purpose.isEmpty
                                ? null
                                : Text(task.purpose)),
                      if (intended.isEmpty)
                        const Text(
                            'No specific planned task is available for these entries.'),
                      if (resumable.length == 1)
                        TextFormField(
                            decoration: const InputDecoration(
                                labelText:
                                    'Why did the plan change? (optional)'),
                            onChanged: (value) => reason = value.trim()),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, 'later'),
                      child: const Text('Later')),
                  if (resumable.length == 1)
                    TextButton(
                        onPressed: () => Navigator.pop(context, 'resume'),
                        child: const Text('Resume task')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, 'review'),
                      child: const Text('Review')),
                ],
              ));
      if (action == 'resume' && resumable.length == 1) {
        final task = resumable.single;
        await widget.store.startSession(PilotSession(
            id: newId(), taskId: task.id, startedAt: DateTime.now()));
        final relevantBlocks = blocks
            .where((block) => block.taskId == task.id)
            .map((block) => block.id)
            .toSet();
        for (final assessment in fresh.where((item) => item.segments
            .any((segment) => segment.blockIds.any(relevantBlocks.contains)))) {
          await widget.store.review.markReviewed(assessment, reason: reason);
        }
      }
      if (action == 'review' && mounted) {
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
      if (mounted && (_queuedFullReview || _queuedReviewIds.isNotEmpty)) {
        _checkDeviation();
      }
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
        debugShowCheckedModeBanner: false,
        navigatorKey: navigator,
        title: 'Time Management',
        theme: appearanceTheme(Brightness.light, _appearance.accent),
        darkTheme: appearanceTheme(Brightness.dark, _appearance.accent),
        themeMode: appearanceThemeMode(_appearance.mode),
        home: PilotHome(
            store: widget.store,
            tracking: widget.store.tracking,
            organization: widget.store.organization,
            planning: widget.store.planning,
            zoneId: _currentZoneId,
            loadReviewSettings: widget.store.review.settings,
            onAppearance: () => navigator.currentState?.push(
                MaterialPageRoute<void>(
                    builder: (_) => AppearanceHome(
                        initial: _appearance, onSave: _saveAppearance))),
            onPlan: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => PlanningHome(
                    store: widget.store.planning,
                    pilot: widget.store,
                    organization: widget.store.organization,
                    templates: widget.store.templates))),
            onOrganization: () => navigator.currentState?.push(
                MaterialPageRoute<void>(
                    builder: (_) =>
                        OrganizationHome(store: widget.store.organization))),
            onInsights: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => InsightsHome(
                    store: widget.store.review,
                    pilot: widget.store,
                    planning: widget.store.planning,
                    loadOrganization: widget.store.organization.snapshot,
                    definitionForLog: (log) => log.definitionId,
                    loadSleep: () async =>
                        (await widget.store.tracking.sleepSessions())
                            .map((s) => InsightSleep(bedtime: s.bedtime, wakeAt: s.wakeAt, canceled: s.canceled, interruptions: s.interruptions.where((i) => i.end != null || s.wakeAt != null).map((i) => InsightSpan(i.start, i.end ?? s.wakeAt!)).toList()))
                            .toList()))),
            onTemplates: () => navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => TemplateHome(store: widget.store.templates, pilot: widget.store, organization: widget.store.organization, zoneId: _currentZoneId))),
            onDeviceSettings: () {
              navigator.currentState?.push(MaterialPageRoute<void>(
                  builder: (_) => DeviceSettings(
                      device: widget.device,
                      onRefresh: widget.cues.refresh,
                      cueStatus: () => widget.cues.lastError)));
            },
            onReview: () => navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => ReviewHome(store: widget.store.review, pilot: widget.store, planning: widget.store.planning))),
            onAlarms: () => navigator.currentState?.push(MaterialPageRoute<void>(builder: (_) => AlarmSettingsHome(store: widget.store.alarms, zoneId: _currentZoneId))),
            onBackup: () => navigator.currentState?.push(MaterialPageRoute<void>(
                builder: (_) => BackupHome(
                    store: widget.store.backup,
                    onRestored: () async {
                      _prompted.clear();
                      await _reloadAppearance();
                      await widget.cues.refresh();
                    }))),
            onCheckIn: _openCheckIn,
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
                      zoneId: _currentZoneId,
                      hasDeviation: _hasDeviation,
                      onFinishByHand: _openCheckIn));
            }),
      );
}
