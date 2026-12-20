part of 'note_markup.dart';

// Normalize structural punctuation only. A copied table often already has
// paragraph indentation, NBSP padding or inline Quill spans.
final _blankRow = RegExp(r'^[\s\u200b\ufeff]*$');
final _dividerCell = RegExp(r'^:?-+:?$');
final _tableBar = RegExp(r'(?<!\\)\|');
final _pipeCharacters = RegExp('[|｜]');
final _dashVariants = RegExp('[‐‑‒–—―−－]');
final _escapedOrdinal = RegExp(
  r'^(\s*)(\d{1,9})\\([.)])(?=\s|[\u3400-\u9fff])',
);
final _quoted = RegExp(r'^\s*(?:\\?>|＞|❯|&gt;)\s*');
final _compactOrdinal = RegExp(r'^( *)(\d{1,9})[.)](?=[\u3400-\u9fff])');

String _cleanOrdinal(String value) => value
    .replaceFirstMapped(_escapedOrdinal, (m) => '${m[1]}${m[2]}${m[3]}')
    .replaceFirstMapped(_compactOrdinal, (m) => '${m[1]}${m[2]}. ');

String _blockPrefix(String value) {
  final s = value.replaceFirst(
    RegExp(r'^[　\u00a0]+(?=\d+[\\.)、．）]|[-+*]\s|>)'),
    '',
  );
  return _cleanOrdinal(s).replaceFirst(_quoted, '> ');
}

String? _tableRow(NoteLine line) {
  if (line.attrs.keys.any((k) => k != 'align' && k != 'indent')) return null;
  final row = StringBuffer();
  for (final op in line.body.toList()) {
    final a = op.attributes;
    final data = op.data;
    if (data is Map && data[inlineMathKey] is String) {
      row.write(data[inlineMathKey]);
      continue;
    }
    if (data is! String) return null;
    if (a == null || a.isEmpty || data.trim().isEmpty) {
      row.write(data);
      continue;
    }
    // Preserve the column separators outside emphasis delimiters.
    final pieces = data.split(_tableBar);
    for (var i = 0; i < pieces.length; i++) {
      if (i != 0) row.write('|');
      final part = pieces[i];
      var content = part.trim();
      if (content.isEmpty) {
        row.write(part);
        continue;
      }
      if (a['code'] == true) {
        if (content.contains('`')) return null;
        content = '`$content`';
      } else {
        if (a['bold'] == true) content = '**$content**';
        if (a['italic'] == true) content = '*$content*';
        if (a['strike'] == true) content = '~~$content~~';
        if (a['link'] is String) content = '[$content](${a['link']})';
      }
      row.write(part.replaceFirst(part.trim(), content));
    }
  }
  return row
      .toString()
      .replaceAll(_invisible, '')
      .replaceAll(_nbsp, ' ')
      .trim()
      .replaceAll('｜', '|');
}

List<String> _cells(String row) {
  final parts = row.split(_tableBar);
  if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
  if (parts.isNotEmpty && parts.first.isEmpty) parts.removeAt(0);
  return parts;
}

({String source, int end})? _readTable(List<NoteLine> lines, int start) {
  if (start + 1 >= lines.length ||
      !_pipeCharacters.hasMatch(lineText(lines[start].body))) {
    return null;
  }
  int skipBlanks(int i) {
    while (i < lines.length &&
        lines[i].attrs.isEmpty &&
        _blankRow.hasMatch(lineText(lines[i].body))) {
      i++;
    }
    return i;
  }

  final split = skipBlanks(start + 1);
  if (split >= lines.length || lines[split].attrs.containsKey('code-block')) {
    return null;
  }
  final divider = lineText(lines[split].body)
      .replaceAll(_invisible, '')
      .replaceAll(_nbsp, ' ')
      .trim()
      .replaceAll(_dashVariants, '-')
      .replaceAll('：', ':')
      .replaceAll('｜', '|')
      .replaceAll('　', ' ');
  if (!divider.contains('|')) return null;
  final cells = _cells(divider);
  if (cells.isEmpty || !cells.every((c) => _dividerCell.hasMatch(c.trim()))) {
    return null;
  }
  final head = _tableRow(lines[start]);
  if (head == null || _cells(head).length != cells.length) return null;
  final rows = [head, divider];
  var end = split + 1;
  while (end < lines.length) {
    final at = skipBlanks(end);
    if (at >= lines.length ||
        !_pipeCharacters.hasMatch(lineText(lines[at].body))) {
      break;
    }
    final row = _tableRow(lines[at]);
    if (at != end && (row == null || !row.startsWith('|'))) break;
    if (row == null || !_tableBar.hasMatch(row)) break;
    if (head.startsWith('|') && !row.startsWith('|') && !row.endsWith('|')) {
      break;
    }
    // GFM truncates extra cells. Never drop user data that way.
    final width = _cells(row).length;
    if (width > cells.length || width == 0) break;
    if (width < cells.length && !row.startsWith('|')) break;
    rows.add(row);
    end = at + 1;
  }
  final source = rows.join('\n');
  final parsed = parseNoteTable(source);
  if (parsed == null) return null;
  final count = parsed.children!.whereType<md.Element>().fold<int>(
    0,
    (n, section) => n + (section.children?.length ?? 0),
  );
  if (count != rows.length - 1) return null;
  return (source: source, end: end);
}

// Repair already-styled headings and quoted/list paragraphs without
// flattening their inline formatting or mistaking dates for list items.
NoteLine _repairPrefix(NoteLine line) {
  if (line.attrs.containsKey('code-block') || line.body.isEmpty) return line;
  final first = line.body.first;
  if (first.data is! String ||
      first.attributes?['code'] == true ||
      first.attributes?['link'] != null) {
    return line;
  }
  final raw = lineText(line.body);
  final text = raw.trimLeft();
  if (text.isEmpty) return line;
  final offset = raw.length - text.length;
  if (line.attrs.containsKey('header') ||
      line.attrs.containsKey('blockquote')) {
    final marker = _escapedOrdinal.firstMatch(text);
    var body = line.body.slice(offset);
    if (marker != null) {
      final slash = marker[2]!.length;
      body = body.compose(
        Delta()
          ..retain(slash)
          ..delete(1),
      );
    }
    return (body: body, attrs: line.attrs, offset: line.offset);
  }
  if (line.attrs.isNotEmpty) return line;
  final quote = _quoted.firstMatch(text);
  final number = RegExp(
    r'^\d{1,9}\\?[.)](?:\s+|(?=[\u3400-\u9fff]))',
  ).firstMatch(text);
  final prefix = quote ?? number;
  if (prefix == null || prefix.end >= text.length) return line;
  final repaired = (
    body: line.body.slice(offset + prefix.end),
    attrs: quote != null
        ? <String, dynamic>{'blockquote': true}
        : <String, dynamic>{'list': 'ordered'},
    offset: line.offset,
  );
  return quote == null ? repaired : _repairPrefix(repaired);
}
