import '../utils/record_day.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/time_event.dart';
import '../theme/app_theme.dart';

int _end(TimeEvent e) =>
    ((e.addedAt.toLocal().hour - RecordDay.hour) % 24) * 60 +
    e.addedAt.toLocal().minute;
int _start(TimeEvent e) => math.max(
  0,
  _end(e) - (e.recordMode == EventRecordMode.count ? 0 : e.totalMinutes),
);
String _clock(int m) =>
    '${((m ~/ 60 + RecordDay.hour) % 24).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

class ScheduleTimeline extends StatelessWidget {
  const ScheduleTimeline({
    super.key,
    required this.events,
    required this.week,
    required this.date,
    required this.tag,
    required this.color,
    required this.duration,
  });
  final List<TimeEvent> events;
  final bool week;
  final DateTime date;
  final String Function(TimeEvent) tag;
  final Color Function(TimeEvent) color;
  final String Function(int) duration;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final ordered = events.toList()
      ..sort((a, b) => _start(a).compareTo(_start(b)));
    final columns = <String, List<TimeEvent>>{};
    String day(DateTime d) =>
        MaterialLocalizations.of(context).formatShortMonthDay(d);
    if (week) {
      for (var i = 0; i < 7; i++) {
        columns[day(DateTime(date.year, date.month, date.day + i))] = [];
      }
    }
    for (final e in ordered) {
      (columns[week ? day(RecordDay.of(e.addedAt)) : tag(e)] ??= []).add(e);
    }
    final min = _start(ordered.first), max = ordered.map(_end).reduce(math.max);
    final step = max - min <= 120
        ? 10
        : max - min <= 360
        ? 30
        : 60;
    final first = min ~/ step * step,
        last = math.min(
          1440,
          math.max(first + step, ((max + step - 1) ~/ step) * step),
        );
    final row = math.max(44.0, MediaQuery.textScalerOf(context).scale(32));
    final height = (last - first) / step * row + 24;
    final guide = AppTheme.resolve(context, AppTheme.border);
    final muted = AppTheme.resolve(context, AppTheme.muted);
    final layouts = [
      for (final g in columns.values) _layout(g, first, step, row),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final axis = MediaQuery.textScalerOf(context).scale(38) + 8;
        final widths = [
          for (final layout in layouts)
            math.max(
              (box.maxWidth - axis) / columns.length,
              (week ? 84.0 : 108.0) * layout.$2,
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${day(date)}   ·   ${_clock(min)} – ${_clock(max)}',
              style: theme.textTheme.labelLarge?.copyWith(color: muted),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: axis,
                  child: Column(
                    children: [
                      const SizedBox(height: 42),
                      SizedBox(
                        height: height,
                        child: Stack(
                          children: [
                            for (int t = first; t <= last; t += step)
                              Positioned(
                                left: 0,
                                top: (t - first) / step * row,
                                child: Text(
                                  _clock(t),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: muted,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (int i = 0; i < widths.length; i++)
                          SizedBox(
                            width: widths[i],
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  height: 42,
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.circle,
                                        size: 9,
                                        color:
                                            columns.values.elementAt(i).isEmpty
                                            ? guide
                                            : color(
                                                columns.values
                                                    .elementAt(i)
                                                    .first,
                                              ),
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          columns.keys.elementAt(i),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelLarge,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  height: height,
                                  child: Stack(
                                    children: [
                                      for (int t = first; t <= last; t += step)
                                        Positioned(
                                          top: (t - first) / step * row,
                                          left: 0,
                                          right: 0,
                                          child: Divider(
                                            height: 1,
                                            color: guide,
                                          ),
                                        ),
                                      for (final entry in layouts[i].$1)
                                        Positioned(
                                          left:
                                              entry.$2 *
                                                  widths[i] /
                                                  layouts[i].$2 +
                                              2,
                                          width: widths[i] / layouts[i].$2 - 4,
                                          top: entry.$3,
                                          height: entry.$4,
                                          child: _block(
                                            context,
                                            entry.$1,
                                            entry.$4,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  // Allocate parallel tracks using rendered bounds, including tiny/count entries.
  (List<(TimeEvent, int, double, double)>, int) _layout(
    List<TimeEvent> items,
    int first,
    int step,
    double row,
  ) {
    final free = <double>[], result = <(TimeEvent, int, double, double)>[];
    for (final e in items) {
      final y = (_start(e) - first) / step * row,
          h = math.max(20.0, (_end(e) - _start(e)) / step * row - 2);
      var k = free.indexWhere((end) => end <= y);
      if (k < 0) {
        k = free.length;
        free.add(0);
      }
      free[k] = y + h;
      result.add((e, k, y, h));
    }
    return (result, math.max(1, free.length));
  }

  Widget _block(BuildContext context, TimeEvent e, double h) {
    final title = e.description.trim().isEmpty ? tag(e) : e.description.trim();
    final time = _clock(_start(e)),
        count = e.recordMode == EventRecordMode.count;
    final info = count
        ? '$title · $time'
        : '$title · $time–${_clock(_end(e))} · ${duration(e.totalMinutes)}';
    final base = color(e),
        surface = AppTheme.resolve(context, AppTheme.surface);
    return Tooltip(
      message: info,
      child: Container(
        alignment: Alignment.topLeft,
        clipBehavior: Clip.antiAlias,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            base.withValues(alpha: count ? 0.31 : 0.19),
            surface,
          ),
          borderRadius: BorderRadius.circular(
            math.min(10, AppTheme.cardRadius(context)),
          ),
          border: Border(left: BorderSide(color: base, width: 2)),
        ),
        child: Text(
          h > 50 ? '$title\n$time' : title,
          maxLines: h > 50 ? 3 : 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(
            context,
          ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
