import '../utils/record_day.dart';
import '../widgets/miuix_controls.dart';
import 'dart:async';
import 'dart:math' as math;

import '../widgets/drafting_ring.dart';
import '../widgets/schedule_timeline.dart';
import 'package:flutter/material.dart';

import '../models/time_event.dart';
import '../theme/app_theme.dart';
import '../utils/ai_generation_helper.dart';
import '../utils/ai_service.dart';
import '../utils/app_localizations.dart';
import '../utils/event_lookups.dart';
import '../utils/format_utils.dart' as fmt;
import '../widgets/app_components.dart';
import '../widgets/responsive_scaffold.dart';

enum StatisticsViewMode { day, week }

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({
    super.key,
    this.active = true,
    required this.events,
    required this.onRefresh,
  });

  final bool active;
  final List<TimeEvent> events;
  final Future<void> Function() onRefresh;

  @override
  State<StatisticsScreen> createState() => _StatisticsScreenState();
}

class _StatisticsScreenState extends State<StatisticsScreen> {
  final AiService _aiService = AiService();
  late DateTime _selectedDate;
  StatisticsViewMode _viewMode = StatisticsViewMode.day;
  int _touchedPieIndex = -1;
  EventLookups _lookups = EventLookups(const {});
  _StatisticsSnapshot? _statsCache;
  List<TimeEvent>? _statsEventsSource;
  StatisticsViewMode? _statsViewMode;
  DateTime? _statsSelectedDate;
  EventLookups? _statsLookupsSource;
  bool _pickedDate = false;
  bool _isAiLoading = false;
  String? _aiInsight;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.events.isEmpty
        ? RecordDay.today
        : RecordDay.of(widget.events.first.addedAt);
    _loadTodoColors();
  }

  @override
  void didUpdateWidget(covariant StatisticsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.events, widget.events)) {
      _loadTodoColors();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    RecordDay.watch(context);
    if (!_pickedDate) {
      _selectedDate = widget.events.isEmpty
          ? RecordDay.today
          : RecordDay.of(widget.events.first.addedAt);
    }
    _clearStatsCache();
  }

  Future<void> _loadTodoColors() async {
    final lookups = await EventLookups.load();
    if (!mounted) {
      return;
    }
    setState(() {
      _lookups = lookups;
    });
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) {
      return;
    }

    setState(() {
      _pickedDate = true;
      _selectedDate = picked;
      _touchedPieIndex = -1;
      _aiInsight = null;
    });
  }

  DateTime get _startOfSelectedWeek => _dateOnly(
    _selectedDate,
  ).subtract(Duration(days: _selectedDate.weekday - 1));

  _StatisticsSnapshot get _stats {
    final cache = _statsCache;
    if (cache != null &&
        identical(_statsEventsSource, widget.events) &&
        _statsViewMode == _viewMode &&
        _statsSelectedDate == _selectedDate &&
        identical(_statsLookupsSource, _lookups)) {
      return cache;
    }

    final events = _computeFilteredEvents();
    final tagStats = _computeTagStats(events);
    final snapshot = _StatisticsSnapshot(
      events: events,
      tagStats: tagStats,
      totalMinutes: events.fold(0, (sum, event) => sum + event.totalMinutes),
    );
    _statsCache = snapshot;
    _statsEventsSource = widget.events;
    _statsViewMode = _viewMode;
    _statsSelectedDate = _selectedDate;
    _statsLookupsSource = _lookups;
    return snapshot;
  }

  List<TimeEvent> get _filteredEvents => _stats.events;

  Map<String, _TagStats> get _tagStats => _stats.tagStats;

  int get _totalMinutes => _stats.totalMinutes;

  void _clearStatsCache() {
    _statsCache = null;
    _statsEventsSource = null;
    _statsViewMode = null;
    _statsSelectedDate = null;
    _statsLookupsSource = null;
  }

  List<TimeEvent> _computeFilteredEvents() {
    if (_viewMode == StatisticsViewMode.day) {
      final day = _dateOnly(_selectedDate);
      return widget.events
          .where((event) => _isSameDay(RecordDay.of(event.addedAt), day))
          .toList()
        ..sort((a, b) => a.addedAt.compareTo(b.addedAt));
    }

    final start = _startOfSelectedWeek;
    final end = start.add(const Duration(days: 7));
    return widget.events.where((event) {
      final timestamp = RecordDay.of(event.addedAt);
      return !timestamp.isBefore(start) && timestamp.isBefore(end);
    }).toList()..sort((a, b) => a.addedAt.compareTo(b.addedAt));
  }

  Map<String, _TagStats> _computeTagStats(List<TimeEvent> events) {
    final stats = <String, _TagStats>{};
    for (final event in events) {
      final label = _tagForEvent(event);
      final current = stats[label];
      stats[label] = _TagStats(
        label: label,
        color: _colorForEvent(event),
        count: (current?.count ?? 0) + 1,
        minutes: (current?.minutes ?? 0) + event.totalMinutes,
      );
    }
    return stats;
  }

  Color _colorForEvent(TimeEvent event) {
    return _lookups.colorForEvent(event);
  }

  String _tagForEvent(TimeEvent event) {
    return _lookups.tagForEvent(
      event,
      (key) => switch (key) {
        'work' => context.l10n.work,
        'study' => context.l10n.study,
        'leisure' => context.l10n.leisure,
        'noTag' => context.l10n.noTag,
        _ => key,
      },
    );
  }

  DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  String _formatDate(DateTime date) => fmt.formatDate(date);

  String _formatDuration(int totalMinutes) {
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (hours == 0) {
      return context.l10n.minutesShort(minutes);
    }
    if (minutes == 0) {
      return context.l10n.hoursShort(hours);
    }
    return context.l10n.hoursMinutesShort(hours, minutes);
  }

  String _formatCompactDuration(int totalMinutes) =>
      fmt.formatCompactDuration(totalMinutes);

  Future<void> _generateAiInsight() async {
    if (_filteredEvents.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.addEntriesBeforeAi)));
      return;
    }

    setState(() {
      _isAiLoading = true;
      _aiInsight = null;
    });

    final result = await AiGenerationHelper.generate(
      context: context,
      aiService: _aiService,
      systemPrompt:
          'You are an insightful time management coach. Respond in concise, practical Chinese. Use markdown bullets.',
      userPrompt: _buildInsightPrompt(),
      setLoading: (loading) {
        if (mounted) {
          setState(() {
            _isAiLoading = loading;
          });
        }
      },
      mounted: mounted,
    );
    if (result != null && mounted) {
      setState(() {
        _aiInsight = result;
      });
    }
  }

  String _buildInsightPrompt() {
    final modeLabel = _viewMode == StatisticsViewMode.day ? '每日' : '每周';
    final rangeLabel = _viewMode == StatisticsViewMode.day
        ? _formatDate(_selectedDate)
        : '${_formatDate(_startOfSelectedWeek)} - ${_formatDate(_startOfSelectedWeek.add(const Duration(days: 6)))}';
    final tagLines = _tagStats.values
        .map(
          (entry) =>
              '- ${entry.label}: ${entry.count}次，${_formatDuration(entry.minutes)}',
        )
        .join('\n');
    final eventLines = _filteredEvents
        .map((event) {
          final time =
              '${event.addedAt.hour.toString().padLeft(2, '0')}:${event.addedAt.minute.toString().padLeft(2, '0')}';
          final label = _tagForEvent(event);
          final title = event.description.trim().isEmpty
              ? '(no title)'
              : event.description.trim();
          final note = event.note.trim().isEmpty
              ? ''
              : '；备注：${event.note.trim()}';
          return '- $time [$label] $title，${event.displayDuration}$note';
        })
        .join('\n');

    return '''
请分析 RecordMyTime 的$modeLabel时间记录，给出：
1. 主要时间流向
2. 精力和节奏观察
3. 可执行的改进建议
4. 明日/下阶段计划建议

范围：$rangeLabel
总记录：${_filteredEvents.length}次
总时长：${_formatDuration(_totalMinutes)}

分类统计：
$tagLines

时间线：
$eventLines
''';
  }

  Widget _buildSummaryCards() {
    return Row(
      children: [
        Expanded(
          child: MetricTile(
            label: context.l10n.entriesMetric,
            value: '${_filteredEvents.length}',
            icon: Icons.numbers,
            accent: AppTheme.resolve(context, AppTheme.primary),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: MetricTile(
            label: context.l10n.trackedTime,
            value: _formatCompactDuration(_totalMinutes),
            icon: Icons.timelapse,
            accent: AppTheme.resolve(context, AppTheme.steel),
          ),
        ),
      ],
    );
  }

  Widget _buildPieChart() {
    // Resolve the display colors here, not in the cached tag totals: the
    // theme can change while the same statistics remain on screen.
    final surface = AppTheme.resolve(context, AppTheme.surface);
    final ink = AppTheme.resolve(context, AppTheme.ink);
    final entries =
        _tagStats.values.map((e) => e.forChart(surface, ink)).toList()
          ..sort((a, b) {
            final scoreA = a.minutes == 0 ? a.count : a.minutes;
            final scoreB = b.minutes == 0 ? b.count : b.minutes;
            return scoreB.compareTo(scoreA);
          });
    final displayValues = <double>[
      for (final entry in entries)
        entry.minutes > 0
            ? entry.minutes.toDouble()
            : math.max(entry.count * 24.0, 12.0),
    ];
    final totalDisplayValue = displayValues.fold<double>(
      0,
      (sum, value) => sum + value,
    );
    final percentages = <double>[
      for (final value in displayValues)
        (value / math.max(totalDisplayValue, 1)) * 100,
    ];

    if (entries.isEmpty) {
      return EmptyState(
        icon: Icons.pie_chart_outline,
        title: context.l10n.noChartDataTitle,
        message: context.l10n.noChartDataMessage,
      );
    }

    final touchedEntry =
        _touchedPieIndex >= 0 && _touchedPieIndex < entries.length
        ? entries[_touchedPieIndex]
        : null;
    final centerEntry = touchedEntry ?? entries.first;
    final centerPercent =
        _touchedPieIndex >= 0 && _touchedPieIndex < percentages.length
        ? percentages[_touchedPieIndex]
        : percentages.first;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          context.l10n.tagShare,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: AppTheme.resolve(context, AppTheme.ink),
          ),
        ),
        const SizedBox(height: 12),
        Center(
          child: SizedBox.square(
            dimension: 240,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: widget.active
                      ? DraftingRing(
                          weights: percentages,
                          colors: [for (final e in entries) e.color],
                          selected: _touchedPieIndex,
                          onPick: (i) {
                            if (i != _touchedPieIndex) {
                              setState(() => _touchedPieIndex = i);
                            }
                          },
                        )
                      : const SizedBox.shrink(),
                ),
                IgnorePointer(
                  child: Container(
                    width: 106,
                    height: 106,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.resolve(context, AppTheme.surface),
                      borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                      border: Border.all(
                        color: centerEntry.color.withValues(alpha: 0.18),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.resolve(
                            context,
                            AppTheme.ink,
                          ).withValues(alpha: 0.045),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (touchedEntry != null) ...[
                            Text(
                              centerEntry.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: AppTheme.operationText(
                                TextStyle(
                                  color: AppTheme.resolve(
                                    context,
                                    AppTheme.muted,
                                  ),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            const SizedBox(height: 5),
                          ],
                          Text(
                            touchedEntry == null
                                ? _formatCompactDuration(_totalMinutes)
                                : '${centerPercent.toStringAsFixed(0)}%',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.operationText(
                              TextStyle(
                                color: AppTheme.legible(
                                  context,
                                  centerEntry.color,
                                  backgroundColor: surface,
                                ),
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        const Divider(),
        for (var i = 0; i < entries.length; i++)
          _LegendRow(
            entry: entries[i],
            percent: percentages[i],
            selected: i == _touchedPieIndex,
            onTap: () => setState(
              () => _touchedPieIndex = i == _touchedPieIndex ? -1 : i,
            ),
          ),
        if (touchedEntry != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: touchedEntry.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
            ),
            child: Text(
              '${context.l10n.tagStatLine(touchedEntry.label, touchedEntry.count, _formatDuration(touchedEntry.minutes))} · ${centerPercent.toStringAsFixed(0)}%',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
      ],
    );
    final panel = AppPanel(
      child: SizedBox(width: double.infinity, child: content),
    );

    return FadeSlideIn(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_touchedPieIndex != -1) {
            setState(() {
              _touchedPieIndex = -1;
            });
          }
        },
        child: panel,
      ),
    );
  }

  Widget _buildTimeline() {
    if (_filteredEvents.isEmpty) {
      return EmptyState(
        icon: Icons.timeline_outlined,
        title: context.l10n.noTimelineTitle,
        message: context.l10n.noTimelineMessage,
      );
    }

    return FadeSlideIn(
      delay: const Duration(milliseconds: 90),
      child: AppPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _viewMode == StatisticsViewMode.day
                  ? context.l10n.dailyTimeline
                  : context.l10n.weeklyTimeline,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: AppTheme.resolve(context, AppTheme.ink),
              ),
            ),
            const SizedBox(height: 14),
            ScheduleTimeline(
              events: _filteredEvents,
              week: _viewMode == StatisticsViewMode.week,
              date: _viewMode == StatisticsViewMode.week
                  ? _startOfSelectedWeek
                  : _selectedDate,
              tag: _tagForEvent,
              color: _colorForEvent,
              duration: _formatDuration,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAiInsightPanel() {
    return FadeSlideIn(
      delay: const Duration(milliseconds: 120),
      child: AppPanel(
        color: AppTheme.resolve(context, AppTheme.surface),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const StudioMark(Icons.auto_awesome_outlined, AppTheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.aiScheduleInsight,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: AppTheme.resolve(context, AppTheme.ink),
                              fontWeight: FontWeight.w900,
                              height: 1.16,
                            ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        context.l10n.aiInsightBody,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTheme.resolve(context, AppTheme.muted),
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _isAiLoading ? null : _generateAiInsight,
                icon: _isAiLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_outlined),
                label: Text(
                  _isAiLoading ? context.l10n.thinking : context.l10n.analyze,
                ),
              ),
            ),
            if (_aiInsight != null) ...[
              const SizedBox(height: 14),
              AiMarkdownBlock(data: _aiInsight!),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildModeControls() {
    return MiuixSegments<StatisticsViewMode>(
      segments: [
        ButtonSegment(
          value: StatisticsViewMode.day,
          label: Text(context.l10n.day),
          icon: const Icon(Icons.today),
        ),
        ButtonSegment(
          value: StatisticsViewMode.week,
          label: Text(context.l10n.week),
          icon: const Icon(Icons.view_week),
        ),
      ],
      selected: {_viewMode},
      onSelectionChanged: (selection) {
        setState(() {
          _viewMode = selection.first;
          _touchedPieIndex = -1;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final rangeLabel = _viewMode == StatisticsViewMode.day
        ? context.l10n.dateRangeDay(_formatDate(_selectedDate))
        : context.l10n.dateRangeWeek(
            _formatDate(_startOfSelectedWeek),
            _formatDate(_startOfSelectedWeek.add(const Duration(days: 6))),
          );

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isLandscape = constraints.maxWidth > constraints.maxHeight;

            final header = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PageIntro(
                  eyebrow: context.l10n.insightsEyebrow,
                  title: context.l10n.insightsTitle,
                  description: rangeLabel,
                  showContext: false,
                  showCompactMeta: true,
                  trailing: QuietIconButton(
                    onPressed: _pickDate,
                    icon: Icons.calendar_month,
                    tooltip: context.l10n.chooseDate,
                  ),
                ),
                const SizedBox(height: 12),
                _buildModeControls(),
                const SizedBox(height: 12),
              ],
            );

            if (layoutSizeOf(context) == AppLayoutSize.desktop) {
              return RefreshIndicator(
                onRefresh: widget.onRefresh,
                child: AdaptiveWorkspace(
                  primaryFlex: 3,
                  secondaryFlex: 4,
                  tertiaryFlex: 4,
                  primary: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SectionHeader(
                              eyebrow: context.l10n.insightsEyebrow,
                              title: context.l10n.insightsTitle,
                              description: rangeLabel,
                              showContext: false,
                              showCompactMeta: true,
                              trailing: QuietIconButton(
                                onPressed: _pickDate,
                                icon: Icons.calendar_month,
                                tooltip: context.l10n.chooseDate,
                              ),
                            ),
                            const SizedBox(height: AppTheme.space3),
                            _buildModeControls(),
                            const SizedBox(height: AppTheme.space3),
                            _buildSummaryCards(),
                            const SizedBox(height: AppTheme.space3),
                            _buildAiInsightPanel(),
                            const SizedBox(height: 32),
                          ],
                        ),
                      ),
                    ],
                  ),
                  secondary: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(child: _buildPieChart()),
                      const SliverToBoxAdapter(child: SizedBox(height: 32)),
                    ],
                  ),
                  tertiary: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverToBoxAdapter(child: _buildTimeline()),
                      const SliverToBoxAdapter(child: SizedBox(height: 32)),
                    ],
                  ),
                ),
              );
            }

            if (isLandscape &&
                constraints.maxWidth >= 740 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18) {
              return RefreshIndicator(
                onRefresh: widget.onRefresh,
                child: SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: SizedBox(
                    height: constraints.maxHeight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppTheme.pagePadding,
                        14,
                        AppTheme.pagePadding,
                        18,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 4,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 32),
                              child: CustomScrollView(
                                slivers: [
                                  SliverToBoxAdapter(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        header,
                                        _buildSummaryCards(),
                                        const SizedBox(height: 12),
                                        _buildAiInsightPanel(),
                                        const SizedBox(height: 12),
                                      ],
                                    ),
                                  ),
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 24,
                                      ),
                                      child: _buildPieChart(),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 5,
                            child: Container(
                              padding: const EdgeInsets.only(top: 0),
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.only(bottom: 104),
                                child: _buildTimeline(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }

            return RefreshIndicator(
              onRefresh: widget.onRefresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(
                  AppTheme.pagePadding,
                  18,
                  AppTheme.pagePadding,
                  104,
                ),
                children: [
                  header,
                  _buildSummaryCards(),
                  const SizedBox(height: 12),
                  _buildPieChart(),
                  const SizedBox(height: 12),
                  _buildAiInsightPanel(),
                  const SizedBox(height: 12),
                  _buildTimeline(),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _StatisticsSnapshot {
  const _StatisticsSnapshot({
    required this.events,
    required this.tagStats,
    required this.totalMinutes,
  });

  final List<TimeEvent> events;
  final Map<String, _TagStats> tagStats;
  final int totalMinutes;
}

class _TagStats {
  const _TagStats({
    required this.label,
    required this.color,
    required this.count,
    required this.minutes,
  });

  final String label;
  final Color color;
  final int count;
  final int minutes;

  _TagStats forChart(Color surface, Color ink) {
    var tone = color.withValues(alpha: 1);
    // The legend text sits on a 12% tint of its own color.
    for (var i = 0; i < 10; i++) {
      final bg = Color.alphaBlend(tone.withValues(alpha: .12), surface);
      final a = bg.computeLuminance() + .05;
      final b = tone.computeLuminance() + .05;
      if (math.max(a, b) / math.min(a, b) >= 4.5) break;
      tone = Color.lerp(tone, ink, .14)!;
    }
    return _TagStats(label: label, color: tone, count: count, minutes: minutes);
  }
}

class _LegendRow extends StatelessWidget {
  const _LegendRow({
    required this.entry,
    required this.percent,
    required this.selected,
    required this.onTap,
  });
  final _TagStats entry;
  final double percent;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(10);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? AppTheme.tint(context, entry.color)
            : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(
                      selected ? Icons.check_circle_rounded : Icons.circle,
                      size: 13,
                      color: entry.color,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    Text(
                      '${percent.toStringAsFixed(0)}%',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 7),
                ExcludeSemantics(
                  child: LinearProgressIndicator(
                    value: (percent / 100).clamp(0, 1),
                    minHeight: 5,
                    borderRadius: radius,
                    color: entry.color,
                    backgroundColor: AppTheme.resolve(
                      context,
                      AppTheme.raisedSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
