import 'pilot_store.dart';

enum AlarmKind { clock, interval, eventOffset, fraction }

enum QuestionType { text, scale, yesNo }

enum QuestionRole {
  activity,
  next,
  physical,
  mental,
  stress,
  deviation,
  custom
}

class AlarmRule {
  const AlarmRule({
    required this.id,
    required this.title,
    required this.kind,
    required this.anchor,
    this.message = '',
    this.sound = 'default',
    this.spoken = false,
    this.opensCheckIn = false,
    this.enabled = true,
    this.delaySeconds = 300,
    this.fractionPercent = 50,
    this.eventMode = 'break',
  });
  final String id, title, message, sound, eventMode;
  final AlarmKind kind;
  final DateTime anchor;
  final bool spoken, opensCheckIn, enabled;
  final int delaySeconds, fractionPercent;
  String get effectiveMessage => message.trim().isEmpty ? title : message;
  AlarmRule withEnabled(bool value) => AlarmRule(
      id: id,
      title: title,
      kind: kind,
      anchor: anchor,
      message: message,
      sound: sound,
      spoken: spoken,
      opensCheckIn: opensCheckIn,
      enabled: value,
      delaySeconds: delaySeconds,
      fractionPercent: fractionPercent,
      eventMode: eventMode);
  Row toRow() => {
        'id': id,
        'title': title,
        'kind': kind.name,
        'anchor': stamp(anchor),
        'message': message,
        'sound': sound,
        'spoken': spoken,
        'opensCheckIn': opensCheckIn,
        'enabled': enabled,
        'delaySeconds': delaySeconds,
        'fractionPercent': fractionPercent,
        'eventMode': eventMode
      };
  factory AlarmRule.fromRow(Row row) => AlarmRule(
      id: row['id'] as String,
      title: row['title'] as String,
      kind: AlarmKind.values.byName(row['kind'] as String),
      anchor: time(row['anchor']),
      message: (row['message'] as String?) ?? '',
      sound: (row['sound'] as String?) ?? 'default',
      spoken: row['spoken'] == true,
      opensCheckIn: row['opensCheckIn'] == true,
      enabled: row['enabled'] == true,
      delaySeconds: row['delaySeconds'] as int,
      fractionPercent: row['fractionPercent'] as int,
      eventMode: row['eventMode'] as String);
  void validate() {
    if (title.trim().isEmpty) throw ArgumentError('Enter an alarm title');
    if ((kind == AlarmKind.interval || kind == AlarmKind.eventOffset) &&
        delaySeconds <= 0) {
      throw ArgumentError('Interval or event delay must be positive');
    }
    if (kind == AlarmKind.fraction &&
        (fractionPercent < 1 || fractionPercent > 100)) {
      throw ArgumentError('Percentage must be 1–100');
    }
    if (eventMode != 'break' && eventMode != 'active') {
      throw ArgumentError('Unknown event');
    }
  }
}

class AlarmOccurrence {
  const AlarmOccurrence(
      {required this.key,
      required this.at,
      required this.message,
      required this.sound,
      required this.spoken,
      this.opensCheckIn = false,
      required this.priority});
  final String key, message, sound;
  final DateTime at;
  final bool spoken, opensCheckIn;

  /// Priority 2 protects end-of-break; 1 ordinary clock events; 0 intermediate cues.
  final int priority;
}

List<AlarmOccurrence> calculateAlarmOccurrences(
    List<AlarmRule> rules, List<PilotSession> sessions, DateTime now,
    {Duration horizon = const Duration(days: 1)}) {
  final result = <AlarmOccurrence>[];
  final through = now.add(horizon);
  void emit(AlarmRule rule, DateTime at, String suffix, int priority) {
    if (at.isAfter(now) && !at.isAfter(through)) {
      result.add(AlarmOccurrence(
          key: 'preset:${rule.id}:$suffix',
          at: at,
          message: rule.effectiveMessage,
          sound: rule.sound,
          spoken: rule.spoken,
          opensCheckIn: rule.opensCheckIn,
          priority: priority));
    }
  }

  for (final rule in rules) {
    if (!rule.enabled) continue;
    rule.validate();
    switch (rule.kind) {
      case AlarmKind.clock:
        emit(rule, rule.anchor, 'clock', 1);
      case AlarmKind.interval:
        final period = Duration(seconds: rule.delaySeconds);
        var next = rule.anchor;
        if (!next.isAfter(now)) {
          final elapsed =
              now.difference(next).inMicroseconds ~/ period.inMicroseconds + 1;
          next = next.add(period * elapsed);
        }
        // Bound expansion so a malformed or unusually short interval cannot fill storage.
        for (var i = 0;
            i < 100 && !next.isAfter(through);
            i++, next = next.add(period)) {
          emit(rule, next, next.millisecondsSinceEpoch.toString(), 1);
        }
      case AlarmKind.eventOffset:
      case AlarmKind.fraction:
        for (final session in sessions
            .where((s) => s.endedAt == null && s.mode == rule.eventMode)) {
          DateTime at;
          if (rule.kind == AlarmKind.eventOffset) {
            at = session.startedAt.add(Duration(seconds: rule.delaySeconds));
          } else {
            final end = session.plannedEnd;
            if (end == null || !end.isAfter(session.startedAt)) continue;
            final duration = end.difference(session.startedAt);
            at = session.startedAt.add(Duration(
                microseconds:
                    (duration.inMicroseconds * rule.fractionPercent / 100)
                        .round()));
          }
          final plannedEnd = session.plannedEnd;
          if (plannedEnd != null && at.isAfter(plannedEnd)) continue;
          final priority = plannedEnd != null &&
                  at.isAtSameMomentAs(plannedEnd) &&
                  session.mode == 'break'
              ? 2
              : 0;
          emit(
              rule, at, '${session.id}:${at.millisecondsSinceEpoch}', priority);
        }
    }
  }
  result.sort((a, b) {
    final byTime = a.at.compareTo(b.at);
    return byTime != 0 ? byTime : b.priority.compareTo(a.priority);
  });
  return result;
}

class CheckInQuestion {
  const CheckInQuestion(
      {required this.id,
      required this.prompt,
      this.type = QuestionType.text,
      this.role = QuestionRole.custom,
      this.required = false,
      this.enabled = true});
  final String id, prompt;
  final QuestionType type;
  final QuestionRole role;
  final bool required, enabled;
  Row toRow() => {
        'id': id,
        'prompt': prompt,
        'type': type.name,
        'role': role.name,
        'required': required,
        'enabled': enabled
      };
  factory CheckInQuestion.fromRow(Row row) => CheckInQuestion(
      id: row['id'] as String,
      prompt: row['prompt'] as String,
      type: QuestionType.values.byName(row['type'] as String),
      role: QuestionRole.values.byName(row['role'] as String),
      required: row['required'] == true,
      enabled: row['enabled'] == true);
}

const defaultQuestions = [
  CheckInQuestion(
      id: 'activity',
      prompt: 'What have you done since the last check-in?',
      role: QuestionRole.activity),
  CheckInQuestion(
      id: 'next', prompt: 'What will you do next?', role: QuestionRole.next),
  CheckInQuestion(
      id: 'physical',
      prompt: 'Physical energy (0–10)',
      role: QuestionRole.physical,
      type: QuestionType.scale),
  CheckInQuestion(
      id: 'mental',
      prompt: 'Mental energy (0–10)',
      role: QuestionRole.mental,
      type: QuestionType.scale),
  CheckInQuestion(
      id: 'stress',
      prompt: 'Stress (0–10)',
      role: QuestionRole.stress,
      type: QuestionType.scale),
  CheckInQuestion(
      id: 'deviation',
      prompt: 'What led you to change your planned activity?',
      role: QuestionRole.deviation),
];

class ConfigurableCheckIn {
  const ConfigurableCheckIn(
      {required this.id,
      required this.startedAt,
      required this.answers,
      required this.questions,
      this.submitted = false});
  final String id;
  final DateTime startedAt;
  final Map<String, String> answers;
  final List<CheckInQuestion> questions;
  final bool submitted;
  bool get complete => questions
      .where((q) => q.required)
      .every((q) => (answers[q.id] ?? '').trim().isNotEmpty);
  Row toRow() => {
        'id': id,
        'startedAt': stamp(startedAt),
        'answers': answers,
        'questions': questions.map((question) => question.toRow()).toList(),
        'submitted': submitted
      };
  factory ConfigurableCheckIn.fromRow(Row row) => ConfigurableCheckIn(
      id: row['id'] as String,
      startedAt: time(row['startedAt']),
      answers: (row['answers'] as Map).cast<String, String>(),
      questions: (row['questions'] as List)
          .map((q) =>
              CheckInQuestion.fromRow((q as Map).cast<String, Object?>()))
          .toList(),
      submitted: row['submitted'] == true);
  PilotCheckIn toPilot() {
    String answer(QuestionRole role) => questions
        .where((q) => q.role == role)
        .map((q) => answers[q.id] ?? '')
        .join('\n');
    int? scale(QuestionRole role) => int.tryParse(answer(role));
    if (!complete) throw StateError('Required questions remain unanswered');
    final notes = questions
        .where((q) =>
            q.role == QuestionRole.custom || q.role == QuestionRole.deviation)
        .where((q) => (answers[q.id] ?? '').trim().isNotEmpty)
        .map((q) => '${q.prompt}: ${answers[q.id]}')
        .join('\n');
    return PilotCheckIn(
        id: id,
        createdAt: startedAt,
        activity: answer(QuestionRole.activity),
        next: answer(QuestionRole.next),
        physicalEnergy: scale(QuestionRole.physical),
        mentalEnergy: scale(QuestionRole.mental),
        stress: scale(QuestionRole.stress),
        notes: notes,
        submitted: true);
  }
}

/// A deviation prompt requires evidence of observed work and a conflicting plan.
bool detectedDeviation(
    List<PilotLog> logs, List<PilotBlock> plans, DateTime since) {
  for (final log in logs) {
    if (log.context != 'active' || !log.end.isAfter(since)) continue;
    final overlaps = plans.where((plan) =>
        plan.start.isBefore(log.end) &&
        (plan.latestEnd ?? plan.end).isAfter(log.start));
    if (overlaps.isNotEmpty &&
        !overlaps.any((plan) => plan.taskId == log.taskId)) return true;
  }
  return false;
}
