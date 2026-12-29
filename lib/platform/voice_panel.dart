import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../domain/pilot_store.dart' hide Row;
import '../domain/voice_commands.dart';
import '../data/sqlite_pilot_store.dart';
import '../ui/activity_log_editor.dart';
import '../data/alarm_settings_store.dart';
import '../data/voice_preferences_store.dart';
import 'device.dart';

class VoicePanel extends StatefulWidget {
  const VoicePanel(
      {required this.store,
      required this.device,
      this.alarmSettings,
      this.hasDeviation,
      this.preferences,
      this.zoneId,
      this.onFinishByHand,
      super.key});
  final PilotStore store;
  final DeviceServices device;
  final AlarmSettingsStore? alarmSettings;
  final Future<bool> Function()? hasDeviation;
  final VoicePreferencesStore? preferences;
  final String? zoneId;
  final VoidCallback? onFinishByHand;

  @override
  State<VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<VoicePanel> {
  final controller = TextEditingController();
  Future<bool> _startBreak(int minutes) async {
    final pilot = widget.store;
    if (pilot is! SQLitePilotStore || !mounted) return false;
    final active = await pilot.tracking.currentActivities();
    if (!mounted) return false;
    final selected = await chooseEndings(context, pilot.tracking, active,
        title: 'Start break', showTime: false);
    if (selected == null || !mounted) return false;
    final at = DateTime.now();
    await pilot.startSession(
        PilotSession(
            id: newId(),
            startedAt: at,
            mode: 'break',
            plannedEnd: at.add(Duration(minutes: minutes))),
        endIds: selected.ids);
    return true;
  }

  late final commands = VoiceCommands(widget.store,
      requestBreak: widget.store is SQLitePilotStore ? _startBreak : null,
      alarmSettings: widget.alarmSettings,
      hasDeviation: widget.hasDeviation,
      zoneId: widget.zoneId);
  String message = 'Enter a command or tap Listen.';
  bool busy = false;
  bool speak = true;
  bool reviewText = true;
  bool handsFree = false;
  bool listening = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _readPreferences();
  }

  Future<void> _readPreferences() async {
    try {
      final prefs = await widget.preferences?.load();
      if (prefs != null && mounted) {
        setState(() {
          speak = prefs.speak;
          reviewText = prefs.reviewText;
          handsFree = prefs.handsFree;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => message =
            'Voice preferences unavailable. You can still enter commands.');
      }
    }
  }

  Future<void> _savePreferences() async {
    try {
      await widget.preferences?.save(VoicePreferences(
          speak: speak, reviewText: reviewText, handsFree: handsFree));
    } catch (error) {
      if (mounted) {
        setState(() => message = 'Could not save voice preferences.');
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.device.stopListening().catchError((_) {});
    controller.dispose();
    super.dispose();
  }

  Future<void> _listen() async {
    final generation = ++_generation;
    setState(() => busy = true);
    try {
      final caps = await widget.device.capabilities();
      if (caps['microphone'] != true) {
        await widget.device.requestMicrophone();
        if (mounted) {
          setState(() => message = 'Allow microphone access, then tap Listen.');
        }
        return;
      }
      setState(() => listening = true);
      final result = await widget.device.listen();
      if (!mounted || generation != _generation || result == null) return;
      setState(() => listening = false);
      controller.text = result;
      if (reviewText) {
        setState(() => message = 'Review the recognized text and submit.');
      } else {
        await _runDialogue(result, generation);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() =>
            message = error.message ?? 'Speech unavailable. Type a command.');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          busy = false;
          listening = false;
        });
      }
    }
  }

  Future<void> _submit() async {
    final input = controller.text.trim();
    if (input.isEmpty) return;
    final generation = ++_generation;
    setState(() => busy = true);
    try {
      await _runDialogue(input, generation);
    } catch (error) {
      if (mounted) setState(() => message = error.toString());
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          busy = false;
          listening = false;
        });
      }
    }
  }

  Future<void> _runDialogue(String input, int generation) async {
    var next = input;
    while (mounted && generation == _generation) {
      final response = await commands.submit(next);
      if (!mounted || generation != _generation) return;
      controller.clear();
      setState(() => message = response);
      if (speak) {
        try {
          await widget.device.speak(response);
        } on PlatformException {
          // The response remains on screen for manual entry.
          return;
        }
      }
      if (!mounted ||
          generation != _generation ||
          !handsFree ||
          reviewText ||
          !commands.pending) return;
      setState(() => listening = true);
      final result = await widget.device.listen();
      if (!mounted || generation != _generation) return;
      setState(() => listening = false);
      if (result == null || result.trim().isEmpty) return;
      next = result;
    }
  }

  Future<void> _cancelListening() async {
    ++_generation;
    commands.cancel();
    await widget.device.stopListening();
    if (mounted) {
      setState(() {
        busy = false;
        listening = false;
        controller.clear();
        message = 'Canceled.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, MediaQuery.viewInsetsOf(context).bottom + 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Voice commands',
              style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          Text(message),
          const SizedBox(height: 12),
          TextField(
              controller: controller,
              decoration: const InputDecoration(
                  labelText: 'Command or reply', border: OutlineInputBorder())),
          SwitchListTile(
              value: speak,
              onChanged: busy
                  ? null
                  : (value) {
                      setState(() => speak = value);
                      _savePreferences();
                    },
              title: const Text('Speak results')),
          SwitchListTile(
              value: reviewText,
              onChanged: busy
                  ? null
                  : (value) {
                      setState(() {
                        reviewText = value;
                        if (value) handsFree = false;
                      });
                      _savePreferences();
                    },
              title: const Text('Review recognized text before submitting')),
          SwitchListTile(
              value: handsFree,
              onChanged: busy
                  ? null
                  : (value) {
                      setState(() {
                        handsFree = value;
                        if (value) {
                          reviewText = false;
                          speak = true;
                        }
                      });
                      _savePreferences();
                    },
              title: const Text('Hands-free follow-up'),
              subtitle: const Text(
                  'Speak prompts, then listen automatically while a command needs a reply.')),
          Row(children: [
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: busy ? null : _listen,
                    icon: const Icon(Icons.mic),
                    label: const Text('Listen'))),
            const SizedBox(width: 12),
            Expanded(
                child: FilledButton(
                    onPressed: busy ? null : _submit,
                    child: const Text('Submit'))),
          ]),
          if (commands.pending)
            TextButton(
                onPressed: busy
                    ? null
                    : () {
                        if (widget.onFinishByHand != null &&
                            commands.pendingCheckIn) {
                          Navigator.pop(context);
                          widget.onFinishByHand!();
                        } else {
                          setState(() {
                            handsFree = false;
                            message =
                                'Continue by typing in the command field.';
                          });
                        }
                      },
                child: const Text('Finish by hand')),
          if (listening)
            TextButton(
                onPressed: _cancelListening,
                child: const Text('Stop listening and cancel')),
          if (commands.pending)
            TextButton(
                onPressed: busy
                    ? null
                    : () {
                        controller.text = 'cancel';
                        _submit();
                      },
                child: const Text('Cancel command')),
          const SizedBox(height: 8),
          const Text(
              'Examples: Create task; Schedule reading tomorrow at 9 AM for 30 minutes; Remind me to stretch in 10 minutes; Log reading for 15 minutes; Check in.'),
        ],
      ),
    );
  }
}
