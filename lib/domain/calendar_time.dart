import 'package:timezone/data/latest_all.dart' as data;
import 'package:timezone/timezone.dart' as tz;

enum FoldChoice { earlier, later }

enum WallTimeIssue { gap, repeated }

class WallTimeCandidate {
  const WallTimeCandidate(
      {required this.instant,
      required this.offset,
      required this.abbreviation});
  final DateTime instant;
  final Duration offset;
  final String abbreviation;

  String get offsetLabel {
    final minutes = offset.inMinutes.abs();
    final sign = offset.isNegative ? '-' : '+';
    return 'UTC$sign${(minutes ~/ 60).toString().padLeft(2, '0')}:'
        '${(minutes % 60).toString().padLeft(2, '0')}';
  }
}

class WallTimeException implements Exception {
  const WallTimeException(this.issue, this.zoneId, this.date, this.minute);
  final WallTimeIssue issue;
  final String zoneId;
  final DateTime date;
  final int minute;
  @override
  String toString() {
    final clock =
        '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';
    final day =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return issue == WallTimeIssue.gap
        ? '$day $clock does not exist in $zoneId. Select a different time or date.'
        : '$day $clock occurs more than once in $zoneId. Choose the earlier or later offset.';
  }
}

class WallTimeResolution {
  const WallTimeResolution(
      {required this.zoneId,
      required this.date,
      required this.minute,
      required this.candidates});
  final String zoneId;
  final DateTime date;
  final int minute;
  final List<WallTimeCandidate> candidates;
  bool get isGap => candidates.isEmpty;
  bool get isRepeated => candidates.length > 1;

  DateTime choose({FoldChoice? fold}) {
    if (isGap) throw WallTimeException(WallTimeIssue.gap, zoneId, date, minute);
    if (isRepeated && fold == null) {
      throw WallTimeException(WallTimeIssue.repeated, zoneId, date, minute);
    }
    return (fold == FoldChoice.later ? candidates.last : candidates.first)
        .instant;
  }
}

bool _initialized = false;

/// The bundled IANA database needs no network or platform dependency. The app
/// supplies a real zone name (for example America/Chicago), not a numeric offset.
void initializeCalendarTime() {
  if (_initialized) return;
  data.initializeTimeZones();
  _initialized = true;
}

/// Date parts identify a local civil day independent of the host timezone.
DateTime civilDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);
DateTime addCivilDays(DateTime date, int days) =>
    DateTime.utc(date.year, date.month, date.day + days);

/// Enumerate candidate offsets, retaining only instants whose inverse mapping
/// yields the requested local wall time. This detects DST folds and gaps rather
/// than accepting timezone's default forward-normalization for nonexistent times.
WallTimeResolution resolveWallTime(String zoneId, DateTime date, int minute) {
  if (minute < 0 || minute >= 1440) {
    throw ArgumentError('Minute must be between 0 and 1439.');
  }
  initializeCalendarTime();
  final location = tz.getLocation(zoneId);
  final local = civilDay(date).add(Duration(minutes: minute));
  final candidates = <WallTimeCandidate>[];
  final seen = <int>{};
  for (final zone in location.zones) {
    final epoch = local.millisecondsSinceEpoch - zone.offset;
    if (!seen.add(epoch)) continue;
    final actual = tz.TZDateTime.fromMillisecondsSinceEpoch(location, epoch);
    if (actual.year != local.year ||
        actual.month != local.month ||
        actual.day != local.day ||
        actual.hour != local.hour ||
        actual.minute != local.minute ||
        actual.second != 0) continue;
    candidates.add(WallTimeCandidate(
        instant: DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true),
        offset: actual.timeZoneOffset,
        abbreviation: actual.timeZoneName));
  }
  candidates.sort((a, b) => a.instant.compareTo(b.instant));
  return WallTimeResolution(
      zoneId: zoneId,
      date: civilDay(date),
      minute: minute,
      candidates: List.unmodifiable(candidates));
}

/// Half-open day boundaries use the supplied calendar zone. Midnight folds
/// choose the earliest instant. Midnight gaps advance to the first valid minute.
/// A fully skipped civil day returns an explicit gap error.
({DateTime start, DateTime end}) calendarDayBounds(
    String zoneId, DateTime date) {
  DateTime firstValid(DateTime day) {
    for (var minute = 0; minute < 1440; minute++) {
      final resolution = resolveWallTime(zoneId, day, minute);
      if (!resolution.isGap) return resolution.choose(fold: FoldChoice.earlier);
    }
    throw WallTimeException(WallTimeIssue.gap, zoneId, day, 0);
  }

  return (start: firstValid(date), end: firstValid(addCivilDays(date, 1)));
}

DateTime dateInZone(String zoneId, DateTime instant) {
  initializeCalendarTime();
  final local = tz.TZDateTime.from(instant, tz.getLocation(zoneId));
  return civilDay(local);
}
