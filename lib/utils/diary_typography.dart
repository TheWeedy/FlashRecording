import 'package:dart_quill_delta/dart_quill_delta.dart';

// Produce a single undoable whitespace edit. Positions are UTF-16 offsets,
// matching Quill; embeds occupy one position. Never reconstruct styled text.
Delta diaryTypography(Delta document) {
  final patch = Delta();
  final line = StringBuffer();
  var protected = false, start = 0, cursor = 0;
  final boundary = RegExp(
    r'(?<=[\u3400-\u9fff])(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])(?=[\u3400-\u9fff])',
  );
  void finish() {
    final text = line.toString();
    if (!protected &&
        text.trim().isNotEmpty &&
        !RegExp(
          r'https?://|www\.|\S+@\S+|^\s*(?:```|#|>|[-*+] |\d+[.)] )',
        ).hasMatch(text)) {
      final leading = RegExp(r'^[ \t　]*').firstMatch(text)!.end;
      if (text.substring(0, leading) != '　　') {
        patch
          ..retain(start - cursor)
          ..insert('　　')
          ..delete(leading);
        cursor = start + leading;
      }
      for (final match in boundary.allMatches(text)) {
        patch
          ..retain(start + match.start - cursor)
          ..insert(' ');
        cursor = start + match.start;
      }
    }
    start += text.length + 1;
    line.clear();
    protected = false;
  }

  for (final op in document.toList()) {
    final attrs = op.attributes ?? {};
    final skip = attrs.keys.any(
      const {
        'code',
        'code-block',
        'list',
        'header',
        'blockquote',
        'link',
        'indent',
      }.contains,
    );
    if (op.data is! String) {
      line.write('\uFFFC');
      protected = true;
      continue;
    }
    final parts = (op.data as String).split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) {
        protected |= skip;
        finish();
      }
      if (parts[i].isNotEmpty) {
        protected |= skip;
        line.write(parts[i]);
      }
    }
  }
  return patch;
}
