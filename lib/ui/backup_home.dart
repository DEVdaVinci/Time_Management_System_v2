import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/backup_store.dart';

class BackupHome extends StatefulWidget {
  const BackupHome({
    super.key,
    required this.store,
    this.onRestored,
  });
  final BackupStore store;
  final Future<void> Function()? onRestored;

  @override
  State<BackupHome> createState() => _BackupHomeState();
}

class _BackupHomeState extends State<BackupHome> {
  static const _channel = MethodChannel('tms/backup');
  bool _busy = false;

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final json = await widget.store.exportJson();
      final stamp =
          DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
      final saved = await _channel.invokeMethod<bool>('writeBackup', {
        'json': json,
        'suggestedName': 'time-management-$stamp.json',
      });
      if (saved == true) _message('Backup saved.');
    } on PlatformException {
      _message('Could not save the backup. Check the chosen location.');
    } on MissingPluginException {
      _message('Backup file selection is unavailable on this platform.');
    } catch (_) {
      _message('Could not export a valid backup.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    try {
      final json = await _channel.invokeMethod<String>('readBackup');
      if (json == null || !mounted) return;
      final summary = await widget.store.inspect(json);
      if (!mounted) return;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Replace current records?'),
          content: Text(
            'Backup from ${summary.createdAt.toLocal()} with '
            '${summary.recordCount} records across '
            '${summary.tables.length} tables. Restoring replaces the current '
            'app data. Save a backup of your current data first if you need it.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restore backup'),
            ),
          ],
        ),
      );
      if (confirm != true) return;
      await widget.store.restoreJson(json);
      try {
        await widget.onRestored?.call();
        _message('Backup restored.');
      } catch (_) {
        _message('Backup restored. Reopen the app to refresh reminders.');
      }
    } on PlatformException {
      _message('Could not open the selected backup.');
    } on MissingPluginException {
      _message('Backup file selection is unavailable on this platform.');
    } on FormatException catch (error) {
      _message(error.message.toString());
    } on BackupRefreshException {
      _message('Backup restored. Reopen the app to refresh its records.');
    } catch (_) {
      _message('Restore failed. Your previous records are intact.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Backup and restore')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Save a copy of your tasks, plans, logs and settings. Backup '
              'files contain plain JSON, including personal records. '
              'Choose a private location you trust.',
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _busy ? null : _export,
              icon: const Icon(Icons.save_outlined),
              label: const Text('Export backup'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _busy ? null : _restore,
              icon: const Icon(Icons.settings_backup_restore),
              label: const Text('Restore from backup'),
            ),
            if (_busy) ...[
              const SizedBox(height: 24),
              const Center(child: CircularProgressIndicator()),
            ],
          ],
        ),
      );
}
