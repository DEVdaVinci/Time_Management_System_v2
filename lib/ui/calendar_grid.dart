import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/pilot_store.dart' hide Row;

DateTime _day(DateTime date) => DateTime(date.year, date.month, date.day);
DateTime _next(DateTime date) => DateTime(date.year, date.month, date.day + 1);

/// The date-oriented views share the same persisted blocks.
class CalendarGrid extends StatelessWidget {
  const CalendarGrid({
    super.key,
    required this.date,
    required this.mode,
    required this.blocks,
    required this.titleFor,
    required this.completedFor,
    required this.onOpen,
    required this.onDay,
    required this.onAdd,
  });

  final DateTime date;
  final int mode;
  final List<PilotBlock> blocks;
  final String Function(String) titleFor;
  final bool Function(String) completedFor;
  final ValueChanged<PilotBlock> onOpen;
  final ValueChanged<DateTime> onDay;
  final ValueChanged<DateTime> onAdd;

  List<PilotBlock> _onDate(DateTime day) => blocks
      .where((block) =>
          block.start.isBefore(_next(day)) &&
          (block.latestEnd ?? block.end).isAfter(_day(day)))
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));

  @override
  Widget build(BuildContext context) {
    return mode == 2 ? _month(context) : _timeline(context);
  }

  Widget _month(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locale = MaterialLocalizations.of(context);
    final first = DateTime(date.year, date.month);
    final offset = first.weekday - 1;
    final start = DateTime(first.year, first.month, 1 - offset);
    final count =
        ((offset + DateTime(date.year, date.month + 1, 0).day + 6) ~/ 7) * 7;
    return Column(children: [
      Row(children: [
        for (var i = 0; i < 7; i++)
          Expanded(
              child: Text(['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][i],
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall)),
      ]),
      const SizedBox(height: 4),
      for (var index = 0; index < count; index += 7)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var col = 0; col < 7; col++)
            Expanded(child: Builder(builder: (context) {
              final cell =
                  DateTime(start.year, start.month, start.day + index + col);
              final items = _onDate(cell);
              final selected = _day(date) == cell;
              final today = _day(DateTime.now()) == cell;
              return Semantics(
                button: true,
                label:
                    '${locale.formatFullDate(cell)}, ${items.length} scheduled items',
                child: InkWell(
                  onTap: () => onDay(cell),
                  child: Container(
                    height: 100,
                    decoration: BoxDecoration(
                      color:
                          selected ? colors.primaryContainer : colors.surface,
                      border:
                          Border.all(color: colors.outlineVariant, width: 0.5),
                    ),
                    padding: const EdgeInsets.all(3),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Align(
                              alignment: Alignment.center,
                              child: Text('${cell.day}',
                                  style: TextStyle(
                                    fontWeight: today
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: cell.month != date.month
                                        ? colors.onSurfaceVariant
                                        : colors.onSurface,
                                  ))),
                          const SizedBox(height: 3),
                          for (final item in items.take(2))
                            Text(
                                '${item.contextLabel == 'Work' ? '' : '${item.contextLabel} · '}${titleFor(item.taskId)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall),
                          if (items.length > 2)
                            Text('+${items.length - 2}',
                                style: Theme.of(context).textTheme.labelSmall),
                        ]),
                  ),
                ),
              );
            })),
        ]),
    ]);
  }

  Widget _timeline(BuildContext context) {
    final start = mode == 1
        ? DateTime(date.year, date.month, date.day - (date.weekday - 1))
        : _day(date);
    final days = List.generate(mode == 1 ? 7 : 1,
        (index) => DateTime(start.year, start.month, start.day + index));
    const hourHeight = 64.0;
    const labelWidth = 62.0;
    final heights = days
        .map((day) => _next(day).difference(day).inMinutes / 60 * hourHeight);
    final height = heights.reduce(math.max);
    final colors = Theme.of(context).colorScheme;
    final locale = MaterialLocalizations.of(context);
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth - labelWidth;
      final columnWidth = mode == 1
          ? math.max(130.0, available / 7)
          : math.max(160.0, available);
      return SizedBox(
        height: 540,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: labelWidth + columnWidth * days.length,
            child: Column(children: [
              Row(children: [
                const SizedBox(width: labelWidth),
                for (final day in days)
                  SizedBox(
                      width: columnWidth,
                      height: 48,
                      child: TextButton(
                          onPressed: () => onDay(day),
                          child: Text(locale.formatMediumDate(day),
                              maxLines: 1, overflow: TextOverflow.ellipsis))),
              ]),
              Expanded(
                  child: SingleChildScrollView(
                child: SizedBox(
                  height: height,
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                            width: labelWidth,
                            child: Stack(children: [
                              for (var i = 0; i < height / hourHeight; i++)
                                Positioned(
                                    top: i * hourHeight,
                                    left: 2,
                                    child: Text(
                                        locale.formatTimeOfDay(
                                            TimeOfDay.fromDateTime(days.first
                                                .add(Duration(hours: i)))),
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelSmall)),
                            ])),
                        for (final day in days)
                          SizedBox(
                              width: columnWidth,
                              height: _next(day).difference(day).inMinutes /
                                  60 *
                                  hourHeight,
                              child: _timelineDay(context, day, columnWidth,
                                  hourHeight, colors)),
                      ]),
                ),
              )),
            ]),
          ),
        ),
      );
    });
  }

  Widget _timelineDay(BuildContext context, DateTime day, double width,
      double hourHeight, ColorScheme colors) {
    final end = _next(day);
    final items = _onDate(day);
    final layout = <_Placement>[];
    final lanes = <DateTime>[];
    for (final item in items) {
      final from = item.start.isBefore(day) ? day : item.start;
      final latest = item.latestEnd ?? item.end;
      final to = latest.isAfter(end) ? end : latest;
      if (!to.isAfter(from)) continue;
      var lane = lanes.indexWhere((until) => !until.isAfter(from));
      if (lane < 0) {
        lane = lanes.length;
        lanes.add(to);
      } else {
        lanes[lane] = to;
      }
      layout.add(_Placement(item, from, to, lane));
    }
    final laneWidth = width / math.max(1, lanes.length);
    final height = end.difference(day).inMinutes / 60 * hourHeight;
    final locale = MaterialLocalizations.of(context);
    return Stack(children: [
      for (var i = 0; i < height / (hourHeight / 4); i++)
        Positioned(
            top: i * hourHeight / 4,
            left: 0,
            right: 0,
            height: hourHeight / 4,
            child: GestureDetector(
              onTap: () => onAdd(day.add(Duration(minutes: 15 * i))),
              child: Container(
                  decoration: BoxDecoration(
                      border: Border(
                top: BorderSide(
                    color: i % 4 == 0 ? colors.outline : colors.outlineVariant,
                    width: i % 4 == 0 ? 0.8 : 0.3),
                left: BorderSide(color: colors.outlineVariant, width: 0.5),
              ))),
            )),
      for (final item in layout)
        Positioned(
          top: item.from.difference(day).inSeconds / 3600 * hourHeight,
          left: item.lane * laneWidth + 1,
          width: math.max(1, laneWidth - 2),
          height: math.max(
              1,
              math.min(
                  height -
                      item.from.difference(day).inSeconds / 3600 * hourHeight,
                  item.to.difference(item.from).inSeconds / 3600 * hourHeight)),
          child: Semantics(
            button: true,
            label:
                '${item.block.contextLabel}, ${titleFor(item.block.taskId)}, ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(item.block.start))} to ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(item.block.latestEnd ?? item.block.end))}',
            child: Tooltip(
                message: titleFor(item.block.taskId),
                child: Material(
                  color: completedFor(item.block.taskId)
                      ? colors.surfaceContainerHighest
                      : colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(4),
                  child: InkWell(
                    onTap: () => onOpen(item.block),
                    child: ClipRect(
                        child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Text(
                                '${item.block.latestStart != null || item.block.latestEnd != null ? 'Flexible · ' : ''}${item.block.contextLabel} · ${titleFor(item.block.taskId)}',
                                style: Theme.of(context).textTheme.labelSmall,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 2))),
                  ),
                )),
          ),
        ),
    ]);
  }
}

class _Placement {
  const _Placement(this.block, this.from, this.to, this.lane);
  final PilotBlock block;
  final DateTime from, to;
  final int lane;
}
