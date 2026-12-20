import '../utils/record_day.dart';

import 'package:flutter/material.dart';

import '../models/note_item.dart';
import '../theme/app_theme.dart';
import '../utils/app_localizations.dart';
import '../utils/cloud_sync_service.dart';
import '../utils/format_utils.dart' as fmt;
import '../utils/note_persistence.dart';
import '../widgets/app_components.dart';
import '../widgets/archived_items_sheet.dart';
import '../widgets/page_fab.dart';
import '../widgets/responsive_scaffold.dart';
import '../widgets/selection_manager.dart';
import 'note_editor_screen.dart';

class NoteListScreen extends StatefulWidget {
  const NoteListScreen({
    super.key,
    required this.fabController,
    required this.pageIndex,
  });

  final PageFabController fabController;
  final int pageIndex;

  @override
  State<NoteListScreen> createState() => NoteListScreenState();
}

class NoteListScreenState extends State<NoteListScreen>
    with PageFabBinding<NoteListScreen>, SelectionManager<NoteListScreen> {
  final NotePersistenceService _service = NotePersistenceService();

  List<NoteItem> _notes = [];
  List<NoteItem> _archivedNotes = [];
  bool _all = false;
  DateTime? _day;
  List<NoteItem> get _visible {
    final now = RecordDay.today;
    final start = DateTime(now.year, now.month, now.day - 6);
    return _notes
        .where(
          (n) => _day != null
              ? DateUtils.isSameDay(RecordDay.of(n.createdAt), _day)
              : _all || !RecordDay.of(n.updatedAt).isBefore(start),
        )
        .toList();
  }

  Future<void> _calendar() async {
    final dates = _notes.map((n) => RecordDay.of(n.createdAt)).toSet().toList()
      ..sort();
    if (dates.isEmpty) return;
    final date = await showDatePicker(
      context: context,
      initialDate: dates.contains(_day) ? _day : dates.last,
      firstDate: dates.first,
      lastDate: dates.last,
      selectableDayPredicate: dates.contains,
    );
    if (mounted && date != null) {
      setState(() {
        _day = date;
        _focusedNoteId = null;
      });
    }
  }

  String? _focusedNoteId;
  bool _isLoading = true;

  @override
  PageFabController get pageFabController => widget.fabController;

  @override
  int get pageFabIndex => widget.pageIndex;

  @override
  bool get pageFabReady => !_isLoading;

  @override
  void onSelectionChanged() {
    schedulePageFabSync();
  }

  @override
  void initState() {
    super.initState();
    _loadNotes();
  }

  @override
  PageFabConfig buildPageFabConfig() {
    return PageFabConfig(
      tooltip: isSelectionMode ? context.l10n.delete : context.l10n.createNote,
      icon: isSelectionMode ? Icons.delete : Icons.add,
      isDestructive: isSelectionMode,
      onPressed: isSelectionMode ? _deleteSelectedNotes : _openEditor,
      actions: isSelectionMode
          ? [
              ContextualFabAction(
                icon: Icons.archive_outlined,
                tooltip: context.l10n.archiveSelected,
                onPressed: _archiveSelectedNotes,
              ),
              ContextualFabAction(
                icon: Icons.close,
                tooltip: context.l10n.clearSelection,
                onPressed: exitSelectionMode,
              ),
            ]
          : const [],
    );
  }

  Future<void> refreshFromCloud({bool force = true}) async {
    await CloudSyncService.instance.syncNow(force: force);
    await _loadNotes();
  }

  Future<void> _loadNotes() async {
    final notes = await _service.loadActiveNotes();
    final archived = await _service.loadArchivedNotes();
    if (!mounted) {
      return;
    }
    setState(() {
      _notes = notes;
      _archivedNotes = archived;
      _isLoading = false;
    });
    schedulePageFabSync();
  }

  Future<void> _openEditor({NoteItem? note}) async {
    if (isSelectionMode) {
      return;
    }
    final history = note == null ? null : await _service.editorHistory(note);
    if (!mounted) return;
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            NoteEditorScreen(initialNote: note, savedHistory: history),
      ),
    );
    if (result == true) {
      await _loadNotes();
    }
  }

  NoteItem? get _focusedNote {
    final allNotes = _visible;
    if (allNotes.isEmpty) {
      return null;
    }
    final focusedId = _focusedNoteId;
    if (focusedId == null) {
      return allNotes.first;
    }
    for (final note in allNotes) {
      if (note.id == focusedId) {
        return note;
      }
    }
    return allNotes.first;
  }

  Future<void> _archiveNote(NoteItem note) async {
    await _service.archiveNote(note.id);
    await _loadNotes();
  }

  Future<void> _restoreNote(NoteItem note) async {
    await _service.restoreNote(note.id);
    await _loadNotes();
  }

  Future<void> _archiveSelectedNotes() async {
    if (selectedIds.isEmpty) {
      return;
    }
    for (final id in selectedIds) {
      await _service.archiveNote(id);
    }
    if (!mounted) {
      return;
    }
    exitSelectionMode();
    await _loadNotes();
  }

  Future<void> _deleteSelectedNotes() async {
    if (selectedIds.isEmpty) {
      return;
    }
    final shouldDelete =
        await showDialog<bool>(
          context: context,
          builder: (context) => MiuixPrompt(
            title: Text(context.l10n.deleteSelectedNotes),
            content: Text(context.l10n.deleteNotesMessage(selectedIds.length)),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(context.l10n.delete),
              ),
            ],
          ),
        ) ??
        false;
    if (!shouldDelete) {
      return;
    }
    await _service.deleteNotes(selectedIds);
    if (!mounted) {
      return;
    }
    exitSelectionMode();
    await _loadNotes();
  }

  String _formatDateTime(DateTime value) => fmt.formatDateTime(value);

  String _notesHeaderMeta() {
    final entries = [..._notes, ..._archivedNotes];
    if (entries.isEmpty) return '';
    final latest = entries
        .map((n) => n.updatedAt)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    final gap = DateTime.now().difference(latest);
    final label = gap.inDays > 0
        ? context.l10n.ui('${gap.inDays} 天', '${gap.inDays}d', '${gap.inDays}日')
        : gap.inHours > 0
        ? context.l10n.ui(
            '${gap.inHours} 小时',
            '${gap.inHours}h',
            '${gap.inHours}時間',
          )
        : context.l10n.ui(
            '${gap.inMinutes.clamp(0, 59)} 分钟',
            '${gap.inMinutes.clamp(0, 59)}m',
            '${gap.inMinutes.clamp(0, 59)}分',
          );
    return context.l10n.ui(
      '距上次编辑 $label',
      'Last edit: $label ago',
      '最終編集から$label',
    );
  }

  Future<void> _showArchivedNotes() async {
    await showArchivedItemsSheet(
      context: context,
      eyebrow: context.l10n.notesEyebrow,
      title: context.l10n.archivedNotes,
      emptyMessage: context.l10n.noArchivedNotes,
      itemCount: _archivedNotes.length,
      itemBuilder: (context, index) =>
          _buildNoteCard(_archivedNotes[index], archived: true),
    );
  }

  Widget _buildNoteCard(
    NoteItem note, {
    bool archived = false,
    bool desktop = false,
    bool focused = false,
  }) {
    final isSelected = selectedIds.contains(note.id) || focused;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : AppTheme.fast,
        curve: AppTheme.motionCurve,
        decoration: BoxDecoration(
          color: isSelected
              ? AppTheme.resolve(context, AppTheme.copperSoft)
              : AppTheme.resolve(context, AppTheme.surface),
          borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
          border: Border.all(
            color: isSelected
                ? AppTheme.resolve(context, AppTheme.copper)
                : AppTheme.resolve(context, AppTheme.border),
          ),
          boxShadow: isSelected ? [] : AppTheme.cardShadow,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
          onTap: desktop
              ? () => setState(() => _focusedNoteId = note.id)
              : archived
              ? () => _openEditor(note: note)
              : isSelectionMode
              ? () => toggleSelection(note.id)
              : () => _openEditor(note: note),
          onLongPress: archived
              ? null
              : () {
                  if (!isSelectionMode) {
                    setState(() {
                      isSelectionMode = true;
                      selectedIds.add(note.id);
                    });
                    schedulePageFabSync();
                  }
                },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(11, 10, 10, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isSelectionMode && !archived) ...[
                  Checkbox(
                    value: isSelected,
                    onChanged: (_) => toggleSelection(note.id),
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        note.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.16,
                            ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        note.plainTextPreview.isEmpty
                            ? context.l10n.ui('空白笔记', 'Blank note', '空白ノート')
                            : note.plainTextPreview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: AppTheme.resolve(context, AppTheme.muted),
                          height: 1.3,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        _formatDateTime(note.updatedAt),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (archived)
                  QuietIconButton(
                    tooltip: context.l10n.restore,
                    onPressed: () => _restoreNote(note),
                    icon: Icons.unarchive_outlined,
                    color: AppTheme.resolve(context, AppTheme.primary),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoteList({required bool desktop}) {
    if (_notes.isEmpty) {
      return SliverToBoxAdapter(
        child: EmptyState(
          icon: Icons.sticky_note_2_outlined,
          title: context.l10n.noNotesTitle,
          message: context.l10n.noNotesMessage,
        ),
      );
    }
    final notes = _visible;
    final focusedId = desktop ? _focusedNote?.id : null;
    return SliverList.builder(
      itemCount: notes.length + 1,
      itemBuilder: (context, index) {
        if (index == notes.length) {
          return Column(
            children: [
              if (notes.isEmpty)
                Text(
                  context.l10n.ui(
                    '这段时间没有日记',
                    'No entries in this period',
                    'この期間の日記はありません',
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: isSelectionMode
                        ? null
                        : () => setState(() {
                            _all = _day != null || !_all;
                            _day = null;
                          }),
                    child: Text(
                      _all && _day == null
                          ? context.l10n.ui('最近七天', 'Last 7 days', '過去7日間')
                          : context.l10n.ui('查看全部', 'View all', 'すべて表示'),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: isSelectionMode ? null : _calendar,
                    icon: const Icon(Icons.calendar_month),
                    label: Text(
                      _day == null
                          ? context.l10n.ui('日历', 'Calendar', 'カレンダー')
                          : MaterialLocalizations.of(
                              context,
                            ).formatShortDate(_day!),
                    ),
                  ),
                ],
              ),
            ],
          );
        }
        return _buildNoteCard(
          notes[index],
          desktop: desktop,
          focused: notes[index].id == focusedId,
        );
      },
    );
  }

  Widget _buildDesktopDetailPanel() {
    final note = _focusedNote;
    if (note == null) {
      return EmptyState(
        icon: Icons.sticky_note_2_outlined,
        title: context.l10n.noNotesTitle,
        message: context.l10n.noNotesMessage,
      );
    }
    final archived = note.archivedAt != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          eyebrow: archived
              ? context.l10n.archivedNotes
              : context.l10n.ui('当前笔记', 'Selected note', '選択中のノート'),
          title: note.title,
          description: context.l10n.updatedAt(_formatDateTime(note.updatedAt)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              QuietIconButton(
                icon: Icons.edit_outlined,
                tooltip: context.l10n.rename,
                onPressed: () => _openEditor(note: note),
              ),
              const SizedBox(width: 4),
              QuietIconButton(
                icon: archived
                    ? Icons.unarchive_outlined
                    : Icons.archive_outlined,
                tooltip: archived ? context.l10n.restore : context.l10n.archive,
                color: archived
                    ? AppTheme.resolve(context, AppTheme.primary)
                    : AppTheme.resolve(context, AppTheme.muted),
                onPressed: () =>
                    archived ? _restoreNote(note) : _archiveNote(note),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppTheme.space3),
        AppPanel(
          child: AiMarkdownBlock(
            data: note.plainTextPreview.isEmpty
                ? context.l10n.ui('空白笔记', 'Blank note', '空白ノート')
                : note.plainTextPreview,
          ),
        ),
      ],
    );
  }

  Widget _buildDesktopLayout() {
    return AdaptiveWorkspace(
      primaryFlex: 4,
      secondaryFlex: 5,
      primary: RefreshIndicator(
        onRefresh: refreshFromCloud,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: SectionHeader(
                eyebrow: context.l10n.notesEyebrow,
                title: isSelectionMode
                    ? context.l10n.selectedCount(selectedIds.length)
                    : context.l10n.notesTitle,
                description: isSelectionMode
                    ? context.l10n.ui(
                        '删除前请确认选中的笔记。',
                        'Review selected notes before deleting them.',
                        '削除する前に選択したノートを確認してください。',
                      )
                    : '',
                showContext: false,
                showCompactMeta: true,
                trailing: QuietIconButton(
                  icon: Icons.archive_outlined,
                  tooltip: context.l10n.archivedNotes,
                  onPressed: _showArchivedNotes,
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppTheme.space3)),
            if (!isSelectionMode && _notesHeaderMeta().isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _notesHeaderMeta(),
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            _buildNoteList(desktop: true),
          ],
        ),
      ),
      secondary: SingleChildScrollView(child: _buildDesktopDetailPanel()),
    );
  }

  @override
  Widget build(BuildContext context) {
    RecordDay.watch(context);
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (isDesktopLayout(context)) {
      return SafeArea(child: _buildDesktopLayout());
    }

    return PopScope(
      canPop: !isSelectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isSelectionMode) {
          exitSelectionMode();
        }
      },
      child: SafeArea(
        child: RefreshIndicator(
          onRefresh: refreshFromCloud,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  AppTheme.pagePadding,
                  18,
                  AppTheme.pagePadding,
                  104,
                ),
                sliver: SliverMainAxisGroup(
                  slivers: [
                    SliverToBoxAdapter(
                      child: PageIntro(
                        eyebrow: context.l10n.notesEyebrow,
                        title: isSelectionMode
                            ? context.l10n.selectedCount(selectedIds.length)
                            : context.l10n.notesTitle,
                        description: isSelectionMode
                            ? context.l10n.ui(
                                '删除前请确认选中的笔记。',
                                'Review selected notes before deleting them.',
                                '削除する前に選択したノートを確認してください。',
                              )
                            : '',
                        showContext: false,
                        showCompactMeta: true,
                        trailing: isSelectionMode
                            ? QuietIconButton(
                                onPressed: exitSelectionMode,
                                icon: Icons.close,
                                tooltip: context.l10n.clearSelection,
                                color: AppTheme.resolve(
                                  context,
                                  AppTheme.danger,
                                ),
                              )
                            : QuietIconButton(
                                onPressed: _showArchivedNotes,
                                icon: Icons.archive_outlined,
                                tooltip: context.l10n.archivedNotes,
                              ),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                    if (!isSelectionMode && _notesHeaderMeta().isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            _notesHeaderMeta(),
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    _buildNoteList(desktop: false),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
