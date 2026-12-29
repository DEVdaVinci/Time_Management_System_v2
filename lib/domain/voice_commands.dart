import 'pilot_store.dart';
import 'alarm_settings.dart';
import '../data/alarm_settings_store.dart';
import 'calendar_time.dart';

/// Deterministic voice and typed operations share the same input validation.
class VoiceCommands {
  VoiceCommands(this.store,
      {DateTime Function()? clock,
      this.requestBreak,
      this.alarmSettings,
      this.hasDeviation,
      this.zoneId})
      : clock = clock ?? DateTime.now;
  final PilotStore store;
  final Future<bool> Function(int minutes)? requestBreak;
  final DateTime Function() clock;
  final AlarmSettingsStore? alarmSettings;
  final Future<bool> Function()? hasDeviation;
  final String? zoneId;
  ConfigurableCheckIn? _checkIn;
  final Map<String, String> _fields = {};
  String? _operation;
  String? _waiting;
  String? _lastResponse;
  List<PilotTask> _choices = [];

  bool get pending => _operation != null;
  bool get pendingCheckIn => _operation == 'checkin';

  String _ask(String field, String question) {
    _waiting = field;
    _lastResponse = question;
    return question;
  }

  void cancel() {
    _operation = null;
    _waiting = null;
    _fields.clear();
    _checkIn = null;
    _choices = [];
  }

  Future<String> submit(String input) async {
    final text = input.trim();
    final lower = text.toLowerCase();
    if (lower == 'cancel') {
      cancel();
      return 'Canceled.';
    }
    if (lower == 'repeat') return _lastResponse ?? 'Enter a command.';
    if (lower == 'finish by hand') {
      final label = _waiting;
      return label == null
          ? 'Continue in the typed command field.'
          : 'Enter the requested $label in the typed command field.';
    }
    if (text.isEmpty) return 'Enter a value.';
    if (_waiting != null) {
      final waiting = _waiting!;
      if (waiting == 'meridiem') {
        final suffix = _normalizeTime(text);
        if (suffix != 'am' && suffix != 'pm') {
          return _ask('meridiem', 'Please say AM or PM.');
        }
        _fields['time'] = '${_normalizeTime(_fields['time'] ?? '')} $suffix';
      } else if (waiting == 'choice') {
        final index = _spokenNumber(
            text.replaceFirst(RegExp(r'^option\s+', caseSensitive: false), ''));
        if (index == null || index < 1 || index > _choices.length) {
          return _ask(
              'choice', 'Choose a number from 1 to ${_choices.length}.');
        }
        final choice = _choices[index - 1];
        _fields['taskId'] = choice.id;
        _fields['title'] = choice.title;
        _choices = [];
      } else {
        _fields[waiting] = text;
        if (waiting == 'title') _fields.remove('taskId');
        if (waiting == 'date' || waiting == 'time') _fields.remove('fold');
      }
      _waiting = null;
    } else if (_operation == null) {
      final normalized = lower.replaceAll('’', "'");
      if (normalized == "read today's schedule" ||
          normalized == "what's next" ||
          normalized == 'what should i be doing now') {
        return _scheduleText(normalized);
      }
      final commands = <String, String>{
        'create task': 'task',
        'schedule': 'schedule',
        'remind me to': 'reminder',
        'log': 'log',
        'save for later': 'capture',
        'start a break': 'break',
        'resume work': 'resume',
        'check in': 'checkin',
      };
      for (final entry in commands.entries) {
        if (lower == entry.key || lower.startsWith('${entry.key} ')) {
          _operation = entry.value;
          final remainder = text.substring(entry.key.length).trim();
          if (remainder.isNotEmpty) _parseInitial(entry.value, remainder);
          break;
        }
      }
      if (_operation == null) {
        return 'Try create task, schedule, remind me to, log, save for later, start a break, resume work, check in, or read today\'s schedule.';
      }
    }
    final result = await _advance();
    _lastResponse = result;
    return result;
  }

  void _parseInitial(String operation, String remainder) {
    var text = remainder;
    if (operation == 'break') {
      _fields['duration'] =
          text.replaceFirst(RegExp(r'^for\s+', caseSensitive: false), '');
      return;
    }
    if (operation == 'task') {
      _fields['title'] =
          text.replaceFirst(RegExp(r'^to\s+', caseSensitive: false), '');
      return;
    }
    if (operation == 'log' || operation == 'schedule') {
      final duration =
          RegExp(r'\s+for\s+(.+)$', caseSensitive: false).firstMatch(text);
      if (duration != null) {
        _fields['duration'] = duration.group(1)!;
        text = text.substring(0, duration.start);
      }
    }
    if (operation == 'schedule' || operation == 'reminder') {
      final relative =
          RegExp(r'\s+in\s+(.+)$', caseSensitive: false).firstMatch(text);
      if (operation == 'reminder' && relative != null) {
        final minutes = parseMinutes(relative.group(1)!);
        if (minutes != null) {
          _fields['instant'] =
              clock().add(Duration(minutes: minutes)).toIso8601String();
          text = text.substring(0, relative.start);
        }
      }
      final timing = RegExp(
              r'\s+(today|tomorrow|\d{4}-\d{2}-\d{2})\s+at\s+(.+)$',
              caseSensitive: false)
          .firstMatch(text);
      if (timing != null) {
        _fields['date'] = timing.group(1)!;
        _fields['time'] = timing.group(2)!;
        text = text.substring(0, timing.start);
      }
    }
    if (text.isNotEmpty) _fields['title'] = text;
  }

  static int? parseMinutes(String input) {
    final value = input.trim().toLowerCase();
    final match = RegExp(r'^(.+?)(?:\s*(minute|minutes|min|hour|hours|hr))?$')
        .firstMatch(value);
    if (match == null) return null;
    var minutes = _spokenNumber(match.group(1)!);
    if (minutes == null) return null;
    if (const ['hour', 'hours', 'hr'].contains(match.group(2))) minutes *= 60;
    return minutes >= 1 && minutes <= 1440 ? minutes : null;
  }

  static int? _spokenNumber(String input) {
    final normalized = input.trim().toLowerCase().replaceAll('-', ' ');
    final digits = int.tryParse(normalized);
    if (digits != null) return digits;
    const small = {
      'zero': 0,
      'one': 1,
      'two': 2,
      'three': 3,
      'four': 4,
      'five': 5,
      'six': 6,
      'seven': 7,
      'eight': 8,
      'nine': 9,
      'ten': 10,
      'eleven': 11,
      'twelve': 12,
      'thirteen': 13,
      'fourteen': 14,
      'fifteen': 15,
      'sixteen': 16,
      'seventeen': 17,
      'eighteen': 18,
      'nineteen': 19,
      'twenty': 20,
      'thirty': 30,
      'forty': 40,
      'fifty': 50,
      'sixty': 60,
      'seventy': 70,
      'eighty': 80,
      'ninety': 90
    };
    final parts = normalized.split(RegExp(r'\s+'));
    if (parts.length == 1) return small[parts.single];
    if (parts.length == 2 &&
        (small[parts[0]] ?? 0) >= 20 &&
        (small[parts[1]] ?? 99) < 10) {
      return small[parts[0]]! + small[parts[1]]!;
    }
    return null;
  }

  static String _normalizeTime(String input) {
    var text = input
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'\ba\s*\.\s*m\.?\b'), 'am')
        .replaceAll(RegExp(r'\bp\s*\.\s*m\.?\b'), 'pm')
        .replaceAll('.', '');
    text = text.replaceAllMapped(
        RegExp(r'\b(a|p)\s+m\b'), (match) => '${match.group(1)}m');
    final meridiem = RegExp(r'\s*(am|pm)$').firstMatch(text);
    final suffix = meridiem?.group(1);
    if (meridiem != null) text = text.substring(0, meridiem.start).trim();
    if (text.isEmpty) return suffix ?? '';
    final number = _spokenNumber(text);
    if (number != null && !RegExp(r'^\d+$').hasMatch(text)) {
      text = number.toString();
    } else if (!RegExp(r'^\d{1,2}(?::\d{2})?$').hasMatch(text)) {
      final parts = text.split(RegExp(r'\s+'));
      if (parts.length >= 2) {
        final hour = _spokenNumber(parts.first);
        final minute = _spokenNumber(parts.skip(1).join(' '));
        if (hour != null && minute != null && minute < 60) {
          text = '$hour:${minute.toString().padLeft(2, '0')}';
        }
      }
    }
    return suffix == null ? text : '$text $suffix';
  }

  static bool _needsMeridiem(String input) {
    final match =
        RegExp(r'^(\d{1,2})(?::\d{2})?$').firstMatch(_normalizeTime(input));
    if (match == null) return false;
    final hour = int.parse(match.group(1)!);
    return hour >= 1 && hour <= 12;
  }

  DateTime? _date(String input) {
    final now = clock();
    final today = DateTime(now.year, now.month, now.day);
    switch (input.trim().toLowerCase()) {
      case 'today':
        return today;
      case 'tomorrow':
        return DateTime(now.year, now.month, now.day + 1);
    }
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(input)) return null;
    final date = DateTime.tryParse(input);
    if (date == null || date.toIso8601String().substring(0, 10) != input) {
      return null;
    }
    return date;
  }

  static (int, int)? parseTime(String input) {
    final lower = _normalizeTime(input);
    if (lower == 'noon') return (12, 0);
    if (lower == 'midnight') return (0, 0);
    final match =
        RegExp(r'^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$').firstMatch(lower);
    if (match == null) return null;
    var hour = int.parse(match.group(1)!);
    final minute = int.tryParse(match.group(2) ?? '0') ?? 0;
    final meridiem = match.group(3);
    if (minute > 59 || hour > 23) return null;
    if (meridiem != null) {
      if (hour < 1 || hour > 12) return null;
      hour = hour % 12 + (meridiem == 'pm' ? 12 : 0);
    } else if (match.group(2) == null ||
        (hour >= 1 && hour <= 12 && !match.group(1)!.startsWith('0'))) {
      return null;
    }
    return (hour, minute);
  }

  DateTime? _resolveScheduledTime(DateTime day, (int, int) clockTime) {
    final zone = zoneId;
    if (zone == null) {
      return DateTime(day.year, day.month, day.day, clockTime.$1, clockTime.$2);
    }
    final resolution =
        resolveWallTime(zone, day, clockTime.$1 * 60 + clockTime.$2);
    if (resolution.isGap) {
      _ask('time',
          'That local time does not exist on this date. Choose a different time.');
      return null;
    }
    final choice = _fields['fold']?.toLowerCase();
    if (resolution.isRepeated && choice != 'earlier' && choice != 'later') {
      _ask('fold',
          'That time occurs twice. Earlier offset ${resolution.candidates.first.offsetLabel} or later offset ${resolution.candidates.last.offsetLabel}?');
      return null;
    }
    return resolution.choose(
        fold: choice == 'earlier'
            ? FoldChoice.earlier
            : choice == 'later'
                ? FoldChoice.later
                : null);
  }

  Future<String> _advance() async {
    final operation = _operation!;
    final now = clock();
    if (operation == 'resume') {
      final sessions = await store.sessions();
      final open = sessions
          .where((s) => s.endedAt == null && s.mode == 'break')
          .firstOrNull;
      if (open == null) {
        cancel();
        return 'No active break to resume.';
      }
      if (open.resumeTaskId == null) {
        cancel();
        return 'No previous work to resume. Choose a task from Today.';
      }
      await store.startSession(
          PilotSession(id: newId(), taskId: open.resumeTaskId, startedAt: now));
      cancel();
      return 'Resumed work.';
    }
    if (operation == 'checkin') {
      final settings = alarmSettings;
      if (settings != null) {
        var draft = _checkIn ?? await settings.pending();
        if (draft == null) {
          final latest = (await store.checkIns())
              .where((item) => item.submitted)
              .map((item) => item.createdAt)
              .toList()
            ..sort();
          final since = latest.isEmpty
              ? now.subtract(const Duration(hours: 1))
              : latest.last;
          final deviated = hasDeviation != null
              ? await hasDeviation!()
              : detectedDeviation(
                  await store.logs(), await store.blocks(), since);
          final questions = (await settings.questions())
              .where((q) =>
                  q.enabled && (q.role != QuestionRole.deviation || deviated))
              .toList();
          draft = ConfigurableCheckIn(
              id: newId(), startedAt: now, answers: {}, questions: questions);
          await settings.saveDraft(draft);
        }
        final answers = {...draft.answers};
        for (final question in draft.questions) {
          final value = _fields[question.id];
          if (value == null) continue;
          if (value.toLowerCase() == 'skip' && !question.required) {
            answers[question.id] = '';
          } else if (question.type == QuestionType.scale &&
              (_spokenNumber(value) == null ||
                  _spokenNumber(value)! < 0 ||
                  _spokenNumber(value)! > 10)) {
            return _ask(question.id, 'Enter a number from 0 to 10.');
          } else if (question.type == QuestionType.yesNo &&
              !['yes', 'no'].contains(value.toLowerCase())) {
            return _ask(question.id, 'Answer yes or no.');
          } else {
            answers[question.id] = question.type == QuestionType.scale
                ? _spokenNumber(value).toString()
                : value;
          }
        }
        _checkIn = draft = ConfigurableCheckIn(
            id: draft.id,
            startedAt: draft.startedAt,
            answers: answers,
            questions: draft.questions);
        await settings.saveDraft(draft);
        for (final question in draft.questions) {
          if (!answers.containsKey(question.id) ||
              (question.required && answers[question.id]!.trim().isEmpty)) {
            return _ask(
                question.id,
                question.prompt +
                    (question.required ? '' : ' You may say skip.'));
          }
        }
        await settings.submit(draft);
        cancel();
        return 'Check-in saved.';
      }
      if (!_fields.containsKey('activity')) {
        return _ask('activity', 'What have you done since the last check-in?');
      }
      if (!_fields.containsKey('next')) {
        return _ask('next', 'What will you do next?');
      }
      if (!_fields.containsKey('physical')) {
        return _ask('physical', 'Physical energy, from zero to ten, or skip?');
      }
      if (!_fields.containsKey('mental')) {
        return _ask('mental', 'Mental energy, from zero to ten, or skip?');
      }
      int? energy(String key) => _spokenNumber(_fields[key]!);
      for (final key in ['physical', 'mental']) {
        final value = energy(key);
        if (_fields[key]!.toLowerCase() != 'skip' &&
            (value == null || value < 0 || value > 10)) {
          return _ask(key, 'Enter a number from zero to ten, or skip.');
        }
      }
      await store.saveCheckIn(PilotCheckIn(
          id: newId(),
          createdAt: now,
          activity: _fields['activity']!,
          next: _fields['next']!,
          physicalEnergy: energy('physical'),
          mentalEnergy: energy('mental')));
      cancel();
      return 'Check-in saved.';
    }
    if (operation != 'break' && (_fields['title'] ?? '').trim().isEmpty) {
      return _ask(
          'title',
          operation == 'capture'
              ? 'What would you like to save for later?'
              : 'Which task or reminder?');
    }
    final title = _fields['title'] ?? '';
    if (operation == 'capture') {
      await store
          .saveCapture(PilotCapture(id: newId(), title: title, createdAt: now));
      cancel();
      return 'Saved for later: $title.';
    }
    if (operation == 'task') {
      if ((_fields['action'] ?? '').isEmpty) {
        return _ask('action', 'What action will complete this task?');
      }
      await store.saveTask(PilotTask(
          id: newId(),
          title: title,
          steps: [PilotStep(id: newId(), title: _fields['action']!)]));
      cancel();
      return 'Task created: $title.';
    }
    if (['log', 'schedule', 'break'].contains(operation)) {
      final minutes = parseMinutes(_fields['duration'] ?? '');
      if (minutes == null) {
        return _ask('duration', 'How many minutes (1–1440)?');
      }
      if (operation == 'break') {
        final request = requestBreak;
        if (request != null) {
          final started = await request(minutes);
          cancel();
          return started
              ? 'Started a $minutes-minute break.'
              : 'Break canceled.';
        }
        final open = (await store.sessions())
            .where((s) => s.endedAt == null)
            .firstOrNull;
        await store.startSession(PilotSession(
            id: newId(),
            startedAt: now,
            mode: 'break',
            plannedEnd: now.add(Duration(minutes: minutes)),
            resumeTaskId:
                open?.mode == 'break' ? open?.resumeTaskId : open?.taskId));
        cancel();
        return 'Started a $minutes-minute break.';
      }
      final matches = (await store.tasks())
          .where((t) =>
              !t.archived &&
              (_fields['taskId'] != null
                  ? t.id == _fields['taskId']
                  : t.title.toLowerCase() == title.toLowerCase()))
          .toList();
      if (matches.length > 1) {
        _choices = matches;
        return _ask(
            'choice',
            'Which task? ${List.generate(matches.length, (index) {
              final task = matches[index];
              final context = [task.category, task.description, task.purpose]
                  .where((value) => value.isNotEmpty)
                  .join(', ');
              return '${index + 1}. ${task.title}${context.isEmpty ? '' : ' ($context)'}';
            }).join('. ')}');
      }
      if (matches.isEmpty && operation == 'schedule') {
        return _ask('title',
            'Choose an unambiguous task name, or cancel and use the task list.');
      }
      if (operation == 'log') {
        await store.saveLog(PilotLog(
            id: newId(),
            taskId: matches.firstOrNull?.id,
            title: title,
            start: now.subtract(Duration(minutes: minutes)),
            end: now));
        cancel();
        return 'Logged $minutes minutes of $title.';
      }
      final date = _date(_fields['date'] ?? '');
      if (date == null) {
        return _ask('date', 'What date? Today, tomorrow, or YYYY-MM-DD.');
      }
      final time = parseTime(_fields['time'] ?? '');
      if (time == null && _needsMeridiem(_fields['time'] ?? '')) {
        return _ask('meridiem', 'AM or PM?');
      }
      if (time == null) {
        return _ask(
            'time', 'What time? Include AM or PM, or use 24-hour time.');
      }
      final start = _resolveScheduledTime(date, time);
      if (start == null) return _lastResponse!;
      await store.saveBlock(PilotBlock(
          id: newId(),
          taskId: matches.single.id,
          start: start,
          end: start.add(Duration(minutes: minutes)),
          zoneId: zoneId));
      cancel();
      return 'Scheduled $title for $minutes minutes at ${start.toLocal().toString().substring(0, 16)}.';
    }
    if (operation == 'reminder') {
      DateTime? due = DateTime.tryParse(_fields['instant'] ?? '');
      if (due == null) {
        final date = _date(_fields['date'] ?? '');
        if (date == null) {
          return _ask('date', 'What date? Today, tomorrow, or YYYY-MM-DD.');
        }
        final time = parseTime(_fields['time'] ?? '');
        if (time == null && _needsMeridiem(_fields['time'] ?? '')) {
          return _ask('meridiem', 'AM or PM?');
        }
        if (time == null) {
          return _ask(
              'time', 'What time? Include AM or PM, or use 24-hour time.');
        }
        due = _resolveScheduledTime(date, time);
        if (due == null) return _lastResponse!;
      }
      if (!due.isAfter(now)) {
        _fields.remove('instant');
        return _ask(
            'date', 'That reminder is in the past. Choose a future date.');
      }
      await store
          .saveReminder(PilotReminder(id: newId(), title: title, dueAt: due));
      cancel();
      return 'Reminder saved: $title, ${due.toLocal().toString().substring(0, 16)}.';
    }
    cancel();
    return 'Unknown command.';
  }

  Future<String> _scheduleText(String command) async {
    final now = clock();
    final end = DateTime(now.year, now.month, now.day + 1);
    final start = DateTime(now.year, now.month, now.day);
    final tasks = {for (final task in await store.tasks()) task.id: task.title};
    final blocks = (await store.blocks()).where((b) {
      if (command == 'what should i be doing now') {
        return !b.start.isAfter(now) && (b.latestEnd ?? b.end).isAfter(now);
      }
      if (command == "what's next") return b.start.isAfter(now);
      return b.start.isBefore(end) && (b.latestEnd ?? b.end).isAfter(start);
    }).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final selected = command == "what's next" && blocks.isNotEmpty
        ? blocks
            .where((block) => block.start.isAtSameMomentAs(blocks.first.start))
        : blocks;
    return selected.isEmpty
        ? 'No matching scheduled tasks.'
        : selected
            .map((b) =>
                '${b.id.startsWith('plan:') ? b.contextLabel : tasks[b.taskId] ?? 'Task'} at ${b.start.hour}:${b.start.minute.toString().padLeft(2, '0')}')
            .join('. ');
  }
}
