import '../utils/note_paste.dart';
import 'note_version_screen.dart';
import '../utils/insert_photos.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../utils/note_media.dart';
import '../widgets/mood_face.dart';
import 'package:dart_quill_delta/dart_quill_delta.dart';

import 'package:flutter/material.dart';
import '../utils/note_markup.dart';
import '../utils/note_export.dart';
import 'package:file_picker/file_picker.dart';
import '../utils/editor_history.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter/services.dart';

import '../models/note_item.dart';
import '../theme/app_theme.dart';
import '../utils/ai_service.dart';
import '../utils/app_localizations.dart';
import '../widgets/note_style.dart';
import '../utils/note_persistence.dart';
import '../widgets/app_components.dart';

class NoteEditorScreen extends StatefulWidget {
  const NoteEditorScreen({super.key, this.initialNote, this.savedHistory});
  final String? savedHistory;

  final NoteItem? initialNote;

  @override
  State<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends State<NoteEditorScreen>
    with WidgetsBindingObserver {
  late final StreamSubscription<DocChange> _changes;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused) &&
        _hasChanges) {
      unawaited(_saveNote(closeAfterSave: false));
    }
  }

  static const _autoSaveDelay = Duration(seconds: 2);

  final NotePersistenceService _service = NotePersistenceService();
  final AiService _aiService = AiService();
  late final TextEditingController _titleController;
  late final QuillController _quillController;
  late final FocusNode _editorFocusNode;
  late final ScrollController _editorScrollController;
  double _extraSpace = 0;
  void _extendPage() {
    final pos = _editorScrollController.position;
    if (!pos.hasContentDimensions || pos.viewportDimension <= 0) return;
    if (pos.extentAfter < pos.viewportDimension * .45 && pos.pixels > 0) {
      setState(() => _extraSpace += pos.viewportDimension * 2);
    }
  }

  Future<void> _top() async {
    _editorFocusNode.unfocus();
    if (MediaQuery.disableAnimationsOf(context)) {
      _editorScrollController.jumpTo(0);
    } else {
      await _editorScrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    }
    if (mounted &&
        _editorScrollController.hasClients &&
        _editorScrollController.offset <= 1) {
      setState(() => _extraSpace = 0);
    }
  }

  late String _lastSavedTitle;
  late String _lastSavedDeltaJson;
  late final String _entryId =
      widget.initialNote?.id ??
      DateTime.now().microsecondsSinceEpoch.toString();
  NoteItem? _currentNote;
  Timer? _autoSaveTimer;
  bool _isSaving = false;
  bool _isAiLoading = false;
  bool _saveAgainAfterCurrent = false;
  bool _closeAfterCurrentSave = false;
  bool _didSave = false;

  String _plainText() => _quillController.document
      .toDelta()
      .toList()
      .map((op) {
        final data = op.data;
        if (data is String) return data;
        return noteSource(data) ?? '\uFFFC';
      })
      .join()
      .trim();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _titleController = TextEditingController(
      text: widget.initialNote?.title ?? '',
    );
    _editorFocusNode = FocusNode();
    _editorScrollController = ScrollController()..addListener(_extendPage);

    final document = widget.initialNote == null
        ? Document()
        : Document.fromJson(jsonDecode(widget.initialNote!.deltaJson) as List);

    restoreEditorHistory(document, widget.savedHistory);
    _quillController = QuillController(
      document: document,
      config: QuillControllerConfig(
        // Quill exposes the shared keyboard/context-menu hook as experimental.
        // ignore: experimental_member_use
        clipboardConfig: QuillClipboardConfig(
          // ignore: experimental_member_use
          onClipboardPaste: () => _pasteMarkdown(automatic: true),
        ),
      ),
      selection: const TextSelection.collapsed(offset: 0),
      readOnly: false,
    );
    _savedTip = _stackTip();
    _currentNote = widget.initialNote;
    _lastSavedTitle = _titleController.text.trim();
    _lastSavedDeltaJson = jsonEncode(
      _quillController.document.toDelta().toJson(),
    );
    _titleController.addListener(_scheduleAutoSave);
    _changes = document.changes.listen((_) => _scheduleAutoSave());
  }

  @override
  void dispose() {
    _autoSaveTimer?.cancel();
    _titleController.removeListener(_scheduleAutoSave);
    _changes.cancel();
    _titleController.dispose();
    _quillController.dispose();
    _editorFocusNode.dispose();
    _editorScrollController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  (Object?, Object?) _stackTip() {
    final stack = _quillController.document.history.stack;
    return (stack.undo.lastOrNull, stack.redo.lastOrNull);
  }

  (Object?, Object?) _savedTip = (null, null);
  bool get _hasChanges {
    final currentTitle = _titleController.text.trim();
    final currentDeltaJson = jsonEncode(
      _quillController.document.toDelta().toJson(),
    );
    return _savedTip != _stackTip() ||
        currentTitle != _lastSavedTitle ||
        currentDeltaJson != _lastSavedDeltaJson;
  }

  bool get _hasPersistableContent {
    if (_currentNote != null) {
      return true;
    }
    final title = _titleController.text.trim();
    final plainText = _plainText();
    return title.isNotEmpty || plainText.isNotEmpty;
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(_autoSaveDelay, () {
      if (_hasChanges) unawaited(_saveNote(closeAfterSave: false));
    });
  }

  Future<void> _saveNote({
    bool closeAfterSave = true,
    bool checkpoint = false,
  }) async {
    if (_isSaving) {
      if (closeAfterSave) {
        _closeAfterCurrentSave = true;
      } else {
        _saveAgainAfterCurrent = true;
      }
      return;
    }
    _autoSaveTimer?.cancel();
    if (!_hasPersistableContent) {
      if (closeAfterSave && mounted) {
        Navigator.of(context).pop(_didSave);
      }
      return;
    }
    _isSaving = true;

    final plainText = _plainText();
    final title = _titleController.text.trim().isEmpty
        ? (plainText.isEmpty ? 'Untitled note' : plainText.split('\n').first)
        : _titleController.text.trim();

    final savedTip = _stackTip();
    final savedInputTitle = _titleController.text.trim();
    final now = DateTime.now();
    final existingNote = _currentNote;
    final note = NoteItem(
      id: _entryId,
      title: title,
      deltaJson: jsonEncode(_quillController.document.toDelta().toJson()),
      plainTextPreview: plainText,
      createdAt: existingNote?.createdAt ?? now,
      updatedAt: now,
      archivedAt: existingNote?.archivedAt,
    );

    try {
      await _service.upsertNote(
        note,
        history: encodeEditorHistory(_quillController.document),
        checkpoint: closeAfterSave || checkpoint,
      );
    } catch (error) {
      _isSaving = false;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
      return;
    }
    _savedTip = savedTip;
    _currentNote = note;
    _lastSavedTitle = savedInputTitle;
    _lastSavedDeltaJson = note.deltaJson;
    _didSave = true;
    _isSaving = false;
    final shouldClose = closeAfterSave || _closeAfterCurrentSave;
    _closeAfterCurrentSave = false;
    if (_saveAgainAfterCurrent && !shouldClose) {
      _saveAgainAfterCurrent = false;
      _scheduleAutoSave();
    }
    _saveAgainAfterCurrent = false;
    if (!mounted) {
      return;
    }
    if (shouldClose && _hasChanges) {
      await _saveNote();
    } else if (shouldClose) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _handleBackNavigation() async {
    if (_isSaving) {
      _closeAfterCurrentSave = true;
      return;
    }
    final plainText = _plainText();
    final title = _titleController.text.trim();
    if (!_hasChanges ||
        (_currentNote == null && title.isEmpty && plainText.isEmpty)) {
      if (mounted) {
        Navigator.of(context).pop(_didSave);
      }
      return;
    }
    await _saveNote();
  }

  Future<void> _showAiWritingSheet() async {
    final instructionController = TextEditingController(
      text: '请续写这篇笔记，保持原有语气。',
    );
    String? aiResult;

    await showAppActionSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            Future<void> runAi(String instruction) async {
              final content = _plainText();
              if (content.isEmpty && _titleController.text.trim().isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(context.l10n.writeSomethingFirst)),
                );
                return;
              }

              setSheetState(() {
                _isAiLoading = true;
                aiResult = null;
              });

              try {
                final result = await _aiService.complete(
                  systemPrompt:
                      'You are a thoughtful writing assistant inside a personal notes app. Respond in polished Chinese unless the user content uses another language.',
                  userPrompt:
                      '''
标题：${_titleController.text.trim().isEmpty ? 'Untitled' : _titleController.text.trim()}

用户指令：
$instruction

当前笔记：
$content
''',
                );
                if (!mounted) {
                  return;
                }
                setSheetState(() {
                  aiResult = result;
                });
              } on AiServiceException catch (error) {
                if (!mounted) {
                  return;
                }
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(
                    content: Text(
                      this.context.l10n.localizeError(error.message),
                    ),
                  ),
                );
              } finally {
                if (mounted) {
                  setSheetState(() {
                    _isAiLoading = false;
                  });
                }
              }
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                18,
                18,
                18,
                MediaQuery.of(context).viewInsets.bottom + 18,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_outlined,
                          color: AppTheme.resolve(context, AppTheme.primary),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.aiWriting,
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ActionChip(
                          avatar: const Icon(Icons.edit_outlined, size: 18),
                          label: Text(context.l10n.polish),
                          onPressed: _isAiLoading
                              ? null
                              : () => runAi('请润色这篇笔记，使表达更清晰、有层次，但保留原意。'),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.notes_outlined, size: 18),
                          label: Text(context.l10n.continueWriting),
                          onPressed: _isAiLoading
                              ? null
                              : () => runAi('请基于已有内容自然续写 2-4 段。'),
                        ),
                        ActionChip(
                          avatar: const Icon(
                            Icons.account_tree_outlined,
                            size: 18,
                          ),
                          label: Text(context.l10n.outline),
                          onPressed: _isAiLoading
                              ? null
                              : () => runAi('请把这篇笔记整理成结构化提纲，并补充可继续展开的问题。'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: instructionController,
                      minLines: 2,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: context.l10n.customInstruction,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isAiLoading
                            ? null
                            : () => runAi(instructionController.text.trim()),
                        icon: _isAiLoading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.psychology_outlined),
                        label: Text(
                          _isAiLoading
                              ? context.l10n.writing
                              : context.l10n.generate,
                        ),
                      ),
                    ),
                    if (aiResult != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(
                            AppTheme.cardRadius(context),
                          ),
                          border: Border.all(
                            color: AppTheme.resolve(context, AppTheme.border),
                          ),
                        ),
                        child: AiMarkdownBlock(data: aiResult!),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () {
                            insertReply(_quillController, aiResult!);
                            Navigator.of(sheetContext).pop();
                          },
                          icon: const Icon(Icons.add),
                          label: Text(context.l10n.insertIntoNote),
                        ),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.find_replace),
                        label: Text(
                          context.l10n.ui(
                            '替换全部正文',
                            'Replace entire body',
                            '本文全体を置き換える',
                          ),
                        ),
                        onPressed: () async {
                          if (!await _confirmReplace() ||
                              !sheetContext.mounted) {
                            return;
                          }
                          final doc = _quillController.document;
                          doc.history.lastRecorded = 0;
                          _quillController.compose(
                            doc.toDelta().diff(replyDelta(aiResult!)),
                            _quillController.selection,
                            ChangeSource.local,
                          );
                          Navigator.pop(sheetContext);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    instructionController.dispose();
  }

  Future<void> _versions() async {
    final rows = await _service.versions(_entryId);
    if (!mounted) return;
    final picked = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(context.l10n.ui('版本历史', 'Version history', '変更履歴')),
        children: [
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                context.l10n.ui(
                  '尚无已保存版本',
                  'No saved versions yet',
                  '保存された履歴はありません',
                ),
              ),
            ),
          for (final row in rows)
            SimpleDialogOption(
              onPressed: () async {
                final restore = await Navigator.push<bool>(
                  ctx,
                  MaterialPageRoute(builder: (c) => NoteVersionScreen(row)),
                );
                if (restore == true && ctx.mounted) Navigator.pop(ctx, row);
              },
              child: ListTile(
                trailing: const Icon(Icons.chevron_right),
                title: Text(
                  '${row['updated_at']}'
                      .replaceFirst('T', ' ')
                      .split('.')
                      .first,
                ),
                subtitle: Text(
                  '${row['title']} · ${row['plain_text_preview']}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
        ],
      ),
    );
    if (!mounted || picked == null || !await _confirmReplace() || !mounted) {
      return;
    }
    if (_isSaving) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.ui(
              '正在保存，请稍后重试',
              'Saving, please retry',
              '保存中です。後でもう一度お試しください',
            ),
          ),
        ),
      );
      return;
    }
    // Force a checkpoint, even inside the regular five-minute window.
    final before = _currentNote;
    if (_hasPersistableContent) {
      await _saveNote(closeAfterSave: false, checkpoint: true);
      if (!mounted || identical(_currentNote, before) || _hasChanges) return;
    }
    final doc = _quillController.document;
    doc.history.lastRecorded = 0;
    _quillController.compose(
      doc.toDelta().diff(
        Delta.fromJson(jsonDecode(picked['delta_json'] as String) as List),
      ),
      _quillController.selection,
      ChangeSource.local,
    );
    _titleController.text = picked['title']?.toString() ?? '';
    setState(() => _pickedMood = null);
    _quillController.updateSelection(
      const TextSelection.collapsed(offset: 0),
      ChangeSource.local,
    );
    if (_editorScrollController.hasClients) _editorScrollController.jumpTo(0);
    _scheduleAutoSave();
  }

  Future<bool> _confirmReplace() async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => MiuixPrompt(
          title: Text(
            context.l10n.ui(
              '替换当前内容？',
              'Replace current content?',
              '現在の内容を置き換えますか？',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.ui('替换', 'Replace', '置き換える')),
            ),
          ],
        ),
      ) ??
      false;
  void _formatNote() {
    final doc = _quillController.document;
    final source = doc.toDelta();
    final patch = noteFormatPatch(source);
    final l = context.l10n;
    if (patch.isNotEmpty) {
      doc.history.lastRecorded = 0;
      _quillController.compose(
        patch,
        _quillController.selection,
        ChangeSource.local,
      );
      doc.history.lastRecorded = 0;
    }
    final tip = _stackTip();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            patch.isEmpty
                ? l.ui('格式已整齐', 'Already formatted', '整形済みです')
                : l.ui('已整理正文格式', 'Note formatted', '整形しました'),
          ),
          action: patch.isEmpty
              ? null
              : SnackBarAction(
                  label: l.ui('撤销', 'Undo', '元に戻す'),
                  onPressed: () {
                    if (mounted && _stackTip() == tip) _quillController.undo();
                  },
                ),
        ),
      );
  }

  Future<bool> _pasteMarkdown({bool automatic = false}) async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return true;
    if (text == null || text.trim().isEmpty) return false;
    if (automatic) {
      if (text == _quillController.pastePlainText &&
          _quillController.pasteDelta.isNotEmpty) {
        return false;
      }
      if (!looksLikeMarkdown(text)) return false;
      final sel = _quillController.selection;
      if (sel.isValid &&
          _quillController.getSelectionStyle().attributes.containsKey(
            'code-block',
          )) {
        return false;
      }
    }
    insertReply(_quillController, text);
    return true;
  }

  Future<void> _pastePlainTextOnly() async {
    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clipboardData?.text;
    if (!mounted || text == null || text.isEmpty) {
      return;
    }

    final selection = _quillController.selection;
    final start = selection.isValid
        ? selection.start
        : _quillController.document.length - 1;
    final length = selection.isValid && !selection.isCollapsed
        ? selection.end - selection.start
        : 0;
    _quillController.replaceText(
      start,
      length,
      text,
      TextSelection.collapsed(offset: start + text.length),
    );
  }

  Widget _buildEditorContextMenu(
    BuildContext context,
    QuillRawEditorState rawEditorState,
  ) {
    final items = <ContextMenuButtonItem>[
      ...rawEditorState.contextMenuButtonItems,
      ContextMenuButtonItem(
        label: context.l10n.ui('粘贴并排版', 'Paste Markdown', 'Markdownとして貼り付け'),
        onPressed: () {
          rawEditorState.hideToolbar();
          _pasteMarkdown();
        },
      ),
      ContextMenuButtonItem(
        label: context.l10n.ui('仅粘贴文本', 'Paste text only', 'テキストのみ貼り付け'),
        onPressed: () {
          rawEditorState.hideToolbar();
          unawaited(_pastePlainTextOnly());
        },
      ),
    ];
    return TextFieldTapRegion(
      child: AdaptiveTextSelectionToolbar.buttonItems(
        buttonItems: items,
        anchors: rawEditorState.contextMenuAnchors,
      ),
    );
  }

  bool _exporting = false;
  Future<void> _export(double scale) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final title = _titleController.text.trim(),
          ext = scale == 0 ? 'png' : 'pdf';
      final snapshot = Delta.from(_quillController.document.toDelta());
      final bytes = await renderNoteExport(
        title,
        snapshot,
        pdf: scale != 0,
        scale: scale,
      );
      if (!mounted) return;
      final name = title.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_');
      final saved = await FilePicker.saveFile(
        fileName: '${name.isEmpty ? "Note" : name.characters.take(70)}.$ext',
        type: FileType.custom,
        allowedExtensions: [ext],
        bytes: bytes,
      );
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui('已导出笔记', 'Note exported', 'ノートを書き出しました'),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  bool _showOutline = true;

  bool _supportsOutline(BuildContext context, BoxConstraints box) =>
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      box.maxWidth >= 520;

  Widget _toolbarRow() => LayoutBuilder(
    builder: (context, box) => Row(
      children: [
        if (_supportsOutline(context, box))
          IconButton(
            tooltip: _showOutline
                ? context.l10n.ui('收起标题目录', 'Hide outline', '目次を閉じる')
                : context.l10n.ui('展开标题目录', 'Show outline', '目次を開く'),
            icon: Icon(_showOutline ? Icons.menu_open : Icons.toc),
            onPressed: () => setState(() => _showOutline = !_showOutline),
          ),
        Expanded(child: _buildEditorToolbar(context)),
        IconButton(
          onPressed: _versions,
          icon: const Icon(Icons.history),
          tooltip: context.l10n.ui("版本历史", "Version history"),
        ),
      ],
    ),
  );

  Widget _outline() => StreamBuilder<DocChange>(
    stream: _quillController.document.changes,
    builder: (context, _) {
      final itemStyle = noteStyles(context).paragraph!.style;
      final headings = noteLines(
        _quillController.document.toDelta(),
      ).where((line) => line.attrs['header'] is int).toList();
      return ListView(
        padding: const EdgeInsets.all(8),
        children: [
          ListTile(
            title: Text(
              context.l10n.ui('标题目录', 'Outline', '目次'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (headings.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                context.l10n.ui('暂无章节标题', 'No headings yet', '見出しはまだありません'),
              ),
            ),
          for (final h in headings)
            ListTile(
              dense: true,
              contentPadding: EdgeInsetsDirectional.only(
                start: 8 + 6.0 * (h.attrs['header'] as int),
              ),
              title: Text(
                lineText(h.body),
                style: itemStyle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                _editorFocusNode.requestFocus();
                _quillController.updateSelection(
                  TextSelection.collapsed(offset: h.offset),
                  ChangeSource.local,
                );
              },
            ),
        ],
      );
    },
  );
  int? _pickedMood;
  void _insertCard(DiaryCardData card) {
    insertDiaryCards(_quillController, [card]);
    if (card.kind == 'mood') setState(() => _pickedMood = card.mood);
  }

  Future<void> _attach(String kind) async {
    final temporary = <File>[];
    try {
      final files = <PlatformFile>[];
      if (kind == 'image' && Platform.isAndroid) {
        final picked = await const MethodChannel(
          'recordmytime/notePhotos',
        ).invokeListMethod<Object?>('pick');
        for (final item in picked ?? []) {
          final map = item as Map;
          final path = map['path'] as String;
          temporary.add(File(path));
          files.add(
            PlatformFile(
              path: path,
              name: map['name'] as String,
              size: map['size'] as int,
            ),
          );
        }
      } else {
        final result = await FilePicker.pickFiles(
          type: FileType.custom,
          allowMultiple: kind == 'image',
          allowedExtensions: kind == 'image'
              ? ['png', 'jpg', 'jpeg', 'webp']
              : ['mp3', 'm4a', 'aac', 'wav'],
        );
        if (result != null) files.addAll(result.files);
      }
      if (!mounted || files.isEmpty) return;
      if (kind == 'image') {
        final ok = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => SafeArea(
              child: SizedBox(
                height: MediaQuery.sizeOf(ctx).height * .62,
                child: Column(
                  children: [
                    ListTile(
                      title: const Text('插入图片'),
                      subtitle: const Text('长按拖动排序 · 每张最多 8 MB'),
                      trailing: FilledButton(
                        onPressed:
                            files.isEmpty ||
                                files.any((f) => f.size > mediaLimit)
                            ? null
                            : () => Navigator.pop(ctx, true),
                        child: Text('插入 ${files.length}'),
                      ),
                    ),
                    Expanded(
                      child: ReorderableListView.builder(
                        buildDefaultDragHandles: false,
                        itemCount: files.length,
                        onReorderItem: (a, b) =>
                            update(() => files.insert(b, files.removeAt(a))),
                        itemBuilder: (ctx, i) {
                          final f = files[i];
                          final provider = f.bytes != null
                              ? MemoryImage(f.bytes!)
                              : FileImage(File(f.path!)) as ImageProvider;
                          return ReorderableDelayedDragStartListener(
                            key: ObjectKey(f),
                            index: i,
                            child: ListTile(
                              leading: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: f.size > mediaLimit
                                    ? const Icon(Icons.warning_amber_rounded)
                                    : Image(
                                        image: ResizeImage(
                                          provider,
                                          width: 180,
                                        ),
                                        width: 56,
                                        height: 56,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) => const Icon(
                                          Icons.broken_image_outlined,
                                        ),
                                      ),
                              ),
                              title: Text(
                                f.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                f.size > mediaLimit
                                    ? '超过 8 MB，请移除'
                                    : '第 ${i + 1} 张',
                              ),
                              trailing: IconButton(
                                tooltip: '移除图片',
                                onPressed: () =>
                                    update(() => files.removeAt(i)),
                                icon: const Icon(Icons.close),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        if (ok != true || !mounted) return;
      }
      final cards = <DiaryCardData>[];
      for (final f in files) {
        if (f.size > mediaLimit) throw const FormatException('请选择 8 MB 以内的附件');
        final bytes = f.bytes ?? await File(f.path!).readAsBytes();
        cards.add(await NoteMedia.store(kind, f.name, bytes));
      }
      if (mounted) {
        if (kind == 'image') {
          insertPhotos(_quillController, cards);
        } else {
          _insertCard(cards.single);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      for (final file in temporary) {
        try {
          await file.delete();
        } on FileSystemException {
          /* Cache may have been cleared. */
        }
      }
    }
  }

  Widget _attachmentRow() => SizedBox(
    height: 52,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (int i = 0; i < moodLabels.length; i++)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 48,
                    ),
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    tooltip: moodLabels[i],
                    isSelected: _pickedMood == i,
                    onPressed: () => _insertCard(
                      DiaryCardData('mood', moodLabels[i], mood: i),
                    ),
                    icon: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _pickedMood == i
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                          width: 1.5,
                        ),
                      ),
                      child: MoodFace(i, size: 29),
                    ),
                  ),
              ],
            ),
          ),
          const VerticalDivider(indent: 10, endIndent: 10, width: 10),
          IconButton(
            tooltip: context.l10n.ui('插入图片', 'Add photos', '画像を追加'),
            onPressed: () => _attach('image'),
            icon: const Icon(Icons.add_photo_alternate_outlined),
          ),
          IconButton(
            tooltip: context.l10n.ui('插入语音文件', 'Add audio', '音声ファイルを追加'),
            onPressed: () => _attach('audio'),
            icon: const Icon(Icons.audio_file_outlined),
          ),
        ],
      ),
    ),
  );
  Widget _titleField() => TextField(
    controller: _titleController,
    maxLines: 1,
    textInputAction: TextInputAction.next,
    onSubmitted: (_) => _editorFocusNode.requestFocus(),
    style: Theme.of(context).textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w700,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    decoration: InputDecoration(
      hintText: context.l10n.title,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    ),
  );

  Widget _buildEditorToolbar(BuildContext context) {
    return Container(
      height: 48,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
        border: Border.all(color: AppTheme.resolve(context, AppTheme.border)),
        boxShadow: AppTheme.cardShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppTheme.cardRadius(context)),
        child: QuillSimpleToolbar(
          controller: _quillController,
          config: QuillSimpleToolbarConfig(
            multiRowsDisplay: false,
            toolbarSize: 32,
            showDividers: false,
            showFontFamily: false,
            showFontSize: false,
            showSmallButton: false,
            showInlineCode: false,
            showColorButton: false,
            showBackgroundColorButton: false,
            showAlignmentButtons: false,
            showHeaderStyle: false,
            showCodeBlock: false,
            showIndent: false,
            showDirection: false,
            showSearchButton: false,
            showSubscript: false,
            showSuperscript: false,
            color: Theme.of(context).colorScheme.surface,
            sectionDividerColor: AppTheme.resolve(context, AppTheme.border),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _handleBackNavigation();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: _handleBackNavigation,
            icon: const Icon(Icons.arrow_back),
          ),
          leadingWidth: 44,
          titleSpacing: 4,
          title: MediaQuery.sizeOf(context).width < 540 ? null : _titleField(),
          bottom: MediaQuery.sizeOf(context).width < 540
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(48),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: _titleField(),
                  ),
                )
              : null,
          actions: [
            IconButton(
              tooltip: context.l10n.ui('格式整理', 'Format note', '書式を整える'),
              icon: const Icon(Icons.format_indent_increase),
              onPressed: _formatNote,
            ),
            IconButton(
              tooltip: context.l10n.aiWriting,
              onPressed: _showAiWritingSheet,
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
            PopupMenuButton<double>(
              enabled: !_exporting,
              tooltip: context.l10n.ui('导出笔记', 'Export note', 'ノートを書き出す'),
              icon: const Icon(Icons.ios_share),
              onSelected: _export,
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 0,
                  child: Text(
                    context.l10n.ui(
                      '导出 PNG 长图',
                      'Export long PNG',
                      '縦長のPNG画像で書き出す',
                    ),
                  ),
                ),
                for (final percent in [75, 100, 125, 150])
                  PopupMenuItem(
                    value: percent / 100,
                    child: Text('PDF · $percent%'),
                  ),
              ],
            ),
            IconButton(
              onPressed: _handleBackNavigation,
              tooltip: context.l10n.save,
              icon: const Icon(Icons.check),
            ),
          ],
        ),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: SafeArea(
          child: Column(
            children: [
              _attachmentRow(),
              _toolbarRow(),
              const SizedBox(height: 8),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final outline =
                        _supportsOutline(context, box) && _showOutline;
                    final panelWidth = box.maxWidth < 760 ? 150.0 : 205.0;
                    final available =
                        box.maxWidth - (outline ? panelWidth + 1 : 0);
                    final inset = available < 360
                        ? 16.0
                        : available < 480
                        ? 24.0
                        : ((available - 760) / 2).clamp(32.0, available / 2);
                    final field = QuillEditor.basic(
                      controller: _quillController,
                      focusNode: _editorFocusNode,
                      scrollController: _editorScrollController,
                      config: noteEditorConfig(context).copyWith(
                        placeholder: context.l10n.ui(
                          '开始整理这个想法...',
                          'Start shaping the thought...',
                          'アイデアを整理しましょう…',
                        ),
                        contextMenuBuilder: _buildEditorContextMenu,
                        padding: EdgeInsets.fromLTRB(
                          inset,
                          18,
                          inset,
                          box.maxHeight * 2 + _extraSpace,
                        ),
                      ),
                    );
                    final editor = Stack(
                      fit: StackFit.expand,
                      children: [
                        field,
                        Positioned(
                          right: 12,
                          bottom: 12,
                          child: ListenableBuilder(
                            listenable: _editorScrollController,
                            builder: (context, _) {
                              if (!_editorScrollController.hasClients ||
                                  _editorScrollController.offset < 60) {
                                return const SizedBox.shrink();
                              }
                              return IconButton.filledTonal(
                                tooltip: '回到顶部',
                                onPressed: _top,
                                icon: const Icon(
                                  Icons.vertical_align_top_rounded,
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    );
                    return Row(
                      children: [
                        if (outline) ...[
                          SizedBox(width: panelWidth, child: _outline()),
                          const VerticalDivider(width: 1),
                        ],
                        Expanded(child: editor),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
