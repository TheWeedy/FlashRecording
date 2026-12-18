import 'dart:async';
import 'package:flutter/widgets.dart';
import 'app_preferences_service.dart';

class RecordDay {
  static int get hour =>
      AppPreferencesService.instance.notifier.value.lateRollover ? 4 : 0;
  static DateTime of(DateTime timestamp, {int? boundary}) {
    final t = timestamp.toLocal();
    return DateTime(
      t.year,
      t.month,
      t.day - (t.hour < (boundary ?? hour) ? 1 : 0),
    );
  }

  static DateTime get today => of(DateTime.now());
  static void watch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DaySignal>();
}

// Keep open pages in step across the boundary and after background suspension.
class RecordDayClock extends StatefulWidget {
  const RecordDayClock({super.key, required this.hour, required this.child});
  final int hour;
  final Widget child;
  @override
  State<RecordDayClock> createState() => _ClockState();
}

class _ClockState extends State<RecordDayClock> with WidgetsBindingObserver {
  Timer? timer;
  late DateTime day;
  void schedule() {
    timer?.cancel();
    final now = DateTime.now();
    day = RecordDay.of(now, boundary: widget.hour);
    final next = DateTime(day.year, day.month, day.day + 1, widget.hour);
    timer = Timer(next.difference(now), () => setState(schedule));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    schedule();
  }

  @override
  void didUpdateWidget(RecordDayClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hour != oldWidget.hour) schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(schedule);
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _DaySignal(day, widget.hour, child: widget.child);
}

class _DaySignal extends InheritedWidget {
  const _DaySignal(this.day, this.hour, {required super.child});
  final DateTime day;
  final int hour;
  @override
  bool updateShouldNotify(_DaySignal oldWidget) =>
      day != oldWidget.day || hour != oldWidget.hour;
}
