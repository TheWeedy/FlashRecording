import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import '../utils/app_localizations.dart';
import '../widgets/note_style.dart';
import '../theme/app_theme.dart';

class NoteVersionScreen extends StatefulWidget {
  const NoteVersionScreen(this.row, {super.key});
  final Map<String, Object?> row;

  @override
  State<NoteVersionScreen> createState() => _NoteVersionState();
}

class _NoteVersionState extends State<NoteVersionScreen> {
  QuillController? reader;
  @override
  void initState() {
    super.initState();
    try {
      reader = QuillController(
        document: Document.fromJson(
          jsonDecode(widget.row['delta_json'] as String) as List,
        ),
        selection: const TextSelection.collapsed(offset: 0),
        readOnly: true,
      );
    } catch (_) {
      reader = null;
    }
  }

  @override
  void dispose() {
    reader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final date = widget.row['updated_at']
        .toString()
        .replaceFirst('T', ' ')
        .split('.')
        .first;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.ui('版本详情', 'Version details', 'バージョン詳細')),
        actions: [
          TextButton(
            onPressed: reader == null
                ? null
                : () => Navigator.pop(context, true),
            child: Text(
              l.ui('恢复此版本', 'Restore', '復元'),
              style: const TextStyle(
                fontFamily: AppTheme.fontSerif,
                fontFamilyFallback: AppTheme.fontFallback,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: reader == null
            ? Center(
                child: Text(l.ui('此版本无法读取', 'Unreadable version', '読み込みエラー')),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 4),
                    child: Text(
                      widget.row['title']?.toString() ?? '',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                    child: Text(
                      '$date · ${l.ui("只读", "Read only", "読み取り専用")}',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: Builder(
                      builder: (context) => QuillEditor.basic(
                        controller: reader!,
                        config: QuillEditorConfig(
                          showCursor: false,
                          customStyles: noteStyles(context),
                          embedBuilders: noteEmbeds,
                          padding: const EdgeInsets.fromLTRB(18, 16, 18, 60),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
