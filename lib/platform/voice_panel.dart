import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../domain/pilot_store.dart';
import 'device.dart';

class VoicePanel extends StatefulWidget {
  const VoicePanel({required this.store, required this.device, super.key});
  final PilotStore store;
  final DeviceServices device;

  @override
  State<VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<VoicePanel> {
  final controller = TextEditingController();
  String message = 'Enter a command or tap Listen.';
  bool busy = false;
  bool speak = true;
  String? pendingCapture;

  @override
  void dispose() {
    widget.device.stopListening().catchError((_) {});
    controller.dispose();
    super.dispose();
  }

  Future<void> _listen() async {
    setState(() => busy = true);
    try {
      final caps = await widget.device.capabilities();
      if (caps['microphone'] != true) {
        await widget.device.requestMicrophone();
        if (mounted)
          setState(() => message = 'Allow microphone access, then tap Listen.');
        return;
      }
      final result = await widget.device.listen();
      if (!mounted) return;
      if (result != null) controller.text = result;
      setState(() => message = 'Review the recognized text and submit.');
    } on PlatformException catch (error) {
      if (mounted)
        setState(() =>
            message = error.message ?? 'Speech unavailable. Type a command.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _submit() async {
    final text = controller.text.trim();
    final lower = text.toLowerCase();
    if (text.isEmpty) return;
    setState(() => busy = true);
    String response;
    try {
      if (lower == 'cancel') {
        pendingCapture = null;
        response = 'Canceled.';
      } else if (pendingCapture != null || lower.startsWith('save for later')) {
        final title = pendingCapture != null
            ? text
            : text
                .substring('save for later'.length)
                .trim()
                .replaceFirst(RegExp(r'^:\s*'), '');
        if (title.isEmpty) {
          pendingCapture = 'capture';
          response = 'What would you like to save for later?';
        } else {
          await widget.store.saveCapture(PilotCapture(
              id: newId(), title: title, createdAt: DateTime.now()));
          pendingCapture = null;
          response = 'Saved for later: $title.';
        }
      } else if (lower == "what's next" ||
          lower == 'what should i be doing now' ||
          lower == "read today's schedule") {
        final now = DateTime.now();
        final start = DateTime(now.year, now.month, now.day);
        final end = start.add(const Duration(days: 1));
        final tasks = {
          for (final t in await widget.store.tasks()) t.id: t.title
        };
        final blocks = (await widget.store.blocks())
            .where((b) =>
                b.start.isBefore(end) &&
                b.end.isAfter(start) &&
                (lower == "read today's schedule" || b.end.isAfter(now)))
            .toList()
          ..sort((a, b) => a.start.compareTo(b.start));
        final selected = lower == "what's next" ? blocks.take(1) : blocks;
        response = selected.isEmpty
            ? 'No matching scheduled tasks.'
            : selected
                .map((b) =>
                    '${tasks[b.taskId] ?? 'Task'} at ${b.start.hour}:${b.start.minute.toString().padLeft(2, '0')}')
                .join('. ');
      } else {
        final log =
            RegExp(r'^log (.+) for (\d+) minutes?$', caseSensitive: false)
                .firstMatch(text);
        if (log != null) {
          final title = log.group(1)!;
          final minutes = int.parse(log.group(2)!);
          if (minutes < 1 || minutes > 1440)
            throw ArgumentError('Enter 1–1440 minutes.');
          final matches = (await widget.store.tasks())
              .where((t) => t.title.toLowerCase() == title.toLowerCase())
              .toList();
          if (matches.length > 1)
            throw ArgumentError(
                'Several tasks match. Use the Log screen to choose.');
          final now = DateTime.now();
          await widget.store.saveLog(PilotLog(
              id: newId(),
              title: title,
              taskId: matches.isEmpty ? null : matches.single.id,
              start: now.subtract(Duration(minutes: minutes)),
              end: now));
          response = 'Logged $minutes minutes of $title.';
        } else {
          response =
              'Try “save for later…”, “log … for 15 minutes”, or “read today\'s schedule”. Other commands are available through the app screens.';
        }
      }
      controller.clear();
      if (mounted) setState(() => message = response);
      if (speak) {
        try {
          await widget.device.speak(response);
        } on PlatformException {/* Text remains visible. */}
      }
    } catch (error) {
      if (mounted) setState(() => message = error.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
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
                    labelText: 'Command', border: OutlineInputBorder())),
            SwitchListTile(
                value: speak,
                onChanged: (value) => setState(() => speak = value),
                title: const Text('Speak results')),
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
          ]),
    );
  }
}
