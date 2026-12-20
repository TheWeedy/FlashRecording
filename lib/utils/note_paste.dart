import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'note_markup.dart';

final _wrapper = RegExp(
  r'^`{3}(?:md|markdown)[ \t]*\n([\s\S]*?)\n`{3}$',
  caseSensitive: false,
);
final _markers = RegExp(
  r'^ {0,3}(?:\\?#{1,6} |[-+*] |\d+[.)] |>|~~~|`{3}|\\\[)|\*\*[^\n]+?\*\*|~~\S.+?~~|==\S.+?==|__\S.+?__|\[[^\]]+\]\([^)]+\)|^[ |:\t-]*-{2,}[ |:\t-]*\|[ |:\t-]*$',
  multiLine: true,
);

bool looksLikeMarkdown(String value) =>
    RegExp(
      r'^\s*(?:\d{1,9}\\[.)]\s|\\>|[|｜][ \t:：|｜—–－-]+[|｜])',
      multiLine: true,
    ).hasMatch(value) ||
    _markers.hasMatch(value) ||
    MathSyntax().pattern.hasMatch(value);

Delta replyDelta(String raw) {
  final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trimRight();
  final body = _wrapper.firstMatch(text.trim())?[1] ?? text;
  return formattedNote(Delta()..insert('$body\n'), typography: false);
}

// Compose only the selected range. An inline fragment shares its surrounding
// paragraph; standalone blocks need their own line terminators in Quill.
void insertReply(QuillController controller, String raw) {
  if (raw.trim().isEmpty || controller.readOnly) return;
  final doc = controller.document, sel = controller.selection;
  final limit = doc.length - 1;
  final start = sel.isValid ? sel.start.clamp(0, limit) : limit;
  final end = sel.isValid ? sel.end.clamp(start, limit) : start;
  final fragment = replyDelta(raw);
  final lines = noteLines(fragment).toList();
  final block =
      lines.length > 1 ||
      lines.first.attrs.isNotEmpty ||
      lines.first.body.toList().any(
        (op) => op.data is Map && !(op.data as Map).containsKey(inlineMathKey),
      );
  final patch = Delta()..retain(start);
  if (block && start > 0 && doc.getPlainText(start - 1, 1) != '\n') {
    patch.insert('\n');
  }
  for (final op in (block ? fragment : lines.first.body).toList()) {
    patch.push(op);
  }
  final cursor =
      start +
      patch
          .toList()
          .where((op) => op.isInsert)
          .fold<int>(0, (n, op) => n + op.length!);
  patch.delete(end - start);
  doc.history.lastRecorded = 0;
  controller.compose(patch, sel, ChangeSource.local);
  controller.updateSelection(
    TextSelection.collapsed(offset: cursor),
    ChangeSource.local,
  );
  doc.history.lastRecorded = 0;
}
