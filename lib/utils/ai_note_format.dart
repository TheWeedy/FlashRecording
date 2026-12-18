part of 'note_markup.dart';

// Only the explicit format action applies these heuristics. Ordinary paste
// must not infer a document title from a short selection.
final _mdWrapper = RegExp(
  r'^(`{3,}|~{3,})[ \t]*(?:markdown|md)\s*$',
  caseSensitive: false,
);
final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final _htmlEmphasis = RegExp(
  r'<(strong|b|em|i|del)>([^<>]+)</\1>',
  caseSensitive: false,
);
final _htmlBreak = RegExp(r'<br\s*/?>', caseSensitive: false);
final _invisible = RegExp(r'[\u200b\ufeff]');
final _nbsp = RegExp(
  r'&(?:nbsp|#160|#x0*a0);|[\u00a0\u202f]',
  caseSensitive: false,
);

List<NoteLine> _prepareAnswer(List<NoteLine> input) {
  final result = <NoteLine>[];
  String? fence, mathEnd;
  int wrapperEnd = -1;
  for (var i = 0; i < input.length; i++) {
    final line = input[i];
    if (i == wrapperEnd) continue;
    if (!_plain(line)) {
      result.add(line);
      continue;
    }
    final raw = lineText(line.body).replaceFirst(RegExp(r'\r$'), '');
    final text = raw.trim();
    if (mathEnd != null) {
      result.add(line);
      if (text.endsWith(mathEnd) || text.isEmpty) mathEnd = null;
      continue;
    }
    if (fence != null) {
      result.add(line);
      if (text.startsWith(fence) && text.replaceAll(fence[0], '').isEmpty) {
        fence = null;
      }
      continue;
    }
    final wrapper = _mdWrapper.firstMatch(text);
    if (wrapper != null && i > wrapperEnd) {
      // A markdown wrapper can itself contain fenced source code.
      String? inner;
      for (var j = i + 1; j < input.length; j++) {
        final row = lineText(input[j].body).trim();
        if (inner != null) {
          if (row == inner) inner = null;
        } else if (row == wrapper[1]) {
          wrapperEnd = j;
          break;
        } else {
          inner = _fence.firstMatch(row)?[1];
        }
      }
      if (wrapperEnd > i) continue;
    }
    fence = _fence.firstMatch(raw)?[1];
    if (text == r'$$' || text == r'\[') mathEnd = text == r'$$' ? r'$$' : r'\]';
    if (fence != null ||
        mathEnd != null ||
        text.contains('|') ||
        text.contains('`') ||
        text.contains(r'$') ||
        text.contains(r'\(') ||
        text.contains(r'\[')) {
      result.add(line);
      continue;
    }
    final clean = raw
        .replaceAll(_invisible, '')
        .replaceAll(_nbsp, ' ')
        .replaceAllMapped(_htmlEmphasis, (m) {
          final mark = switch (m[1]!.toLowerCase()) {
            'del' => '~~',
            'em' || 'i' => '*',
            _ => '**',
          };
          return '$mark${m[2]}$mark';
        });
    for (final part in clean.split(_htmlBreak)) {
      result.add((
        body: Delta()..insert(part),
        attrs: line.attrs,
        offset: line.offset,
      ));
    }
  }
  return result;
}

final _hash = RegExp(r'^(?:\\?[#＃]){1,6}(?=[ \t　]|[\u3400-\u9fff*【])');
final _bullet = RegExp(r'^([ \t]*)(?:[•●▪◦‣・]|[–—](?=\s))\s*');
final _number = RegExp(r'^( *)(\d{1,3})[、．）]\s*');
final _checkbox = RegExp(r'^( *)(☐|☑|✅|□|✔)\uFE0F?\s*');
final _htmlTitle = RegExp(r'^<h([1-6])>(.+)</h\1>$', caseSensitive: false);

String _canonicalMarkdown(String raw) {
  var s = raw.trimRight();
  final title = _htmlTitle.firstMatch(s.trim());
  if (title != null) return '${'#' * int.parse(title[1]!)} ${title[2]}';
  final hash = _hash.firstMatch(s.trimLeft());
  if (hash != null) {
    final marks = hash[0]!.replaceAll(r'\', '').replaceAll('＃', '#');
    return '$marks ${s.trimLeft().substring(hash.end).trimLeft().replaceFirst(RegExp(r'\s+#+$'), '')}';
  }
  s = s
      .replaceFirstMapped(
        _checkbox,
        (m) => '${m[1]}- [${m[2] == "☐" || m[2] == "□" ? " " : "x"}] ',
      )
      .replaceFirstMapped(_bullet, (m) => '${m[1]}- ')
      .replaceFirstMapped(_number, (m) => '${m[1]}${m[2]}. ')
      .replaceFirst(RegExp(r'^\s*[＞❯]\s*'), '> ');
  return s;
}

final _major = RegExp(
  r'^(?:[一二三四五六七八九十百]+[、．.]|第[一二三四五六七八九十百0-9]+(?:[章节篇]|部分))',
);
final _minor = RegExp(r'^(?:[（(][一二三四五六七八九十0-9]+[）)]|\d{1,2}\.\d{1,2}[ \t])');
final _label = RegExp(
  r'^(?:摘要|背景|概述|核心观点|核心结论|关键点|注意事项|示例|解决方案|结论|小结|总结|建议|参考资料|下一步|Summary|Conclusion|Key takeaways|Next steps)[:：]?$',
  caseSensitive: false,
);

NoteLine _inferBlock(
  NoteLine line, {
  required bool first,
  required bool hasBody,
  required bool hasSections,
}) {
  if (line.attrs.isNotEmpty) return line;
  final ops = line.body.toList();
  if (ops.any(
    (op) =>
        op.data is! String ||
        op.attributes?['code'] == true ||
        op.attributes?['link'] != null,
  )) {
    return line;
  }
  final raw = lineText(line.body);
  final text = raw.trim();
  if (text.isEmpty) return line;
  int? level;
  var body = line.body;
  final item = RegExp(
    r'^(?:[•●▪◦‣]|[-+*]\s+|\d{1,3}[、．）]|\d{1,3}[.)]\s+)\s*',
  ).firstMatch(text);
  if (item != null && item.end < text.length) {
    final start = raw.indexOf(text) + item.end;
    return (
      body: body.slice(start, raw.trimRight().length),
      attrs: {'list': RegExp(r'^\d').hasMatch(text) ? 'ordered' : 'bullet'},
      offset: line.offset,
    );
  }
  // Rich text from a browser may put the Markdown prefix and the title
  // in different runs. Slice it away without flattening the title's style.
  final hash = _hash.firstMatch(text);
  if (hash != null) {
    level = hash[0]!.replaceAll(r'\', '').length;
    final rest = text.substring(hash.end).trimLeft();
    if (rest.isEmpty) return line;
    body = body.slice(
      raw.indexOf(text) + text.length - rest.length,
      raw.trimRight().length,
    );
  } else if (text.length <= 42 &&
      !RegExp(r'[。！？；，,;.!?]').hasMatch(text.replaceFirst(_minor, ''))) {
    if (_major.hasMatch(text)) {
      level = 2;
    } else if (_minor.hasMatch(text)) {
      level = 3;
    } else if (RegExp(r'^【[^【】]+】$').hasMatch(text)) {
      level = first && hasBody ? 1 : 2;
      final start = raw.indexOf(text);
      body = body.slice(start + 1, start + text.length - 1);
    } else if (hasBody &&
        (_label.hasMatch(text) ||
            (first &&
                hasSections &&
                text.length <= 28 &&
                RegExp(r'[A-Za-z\u3400-\u9fff]').hasMatch(text) &&
                !text.contains('://') &&
                !RegExp(r'[:：/。？！]$').hasMatch(text)) ||
            (text.length <= 16 && text.endsWith('：')) ||
            ops
                .where((op) => (op.data as String).trim().isNotEmpty)
                .every((op) => op.attributes?['bold'] == true))) {
      level = first && !_label.hasMatch(text) ? 1 : 2;
    }
  }
  if (level == null) return line;
  return (body: body, attrs: {'header': level}, offset: line.offset);
}

Delta _tidyBlocks(Delta source) {
  final lines = noteLines(source).toList();
  final out = Delta();
  var gap = false;
  NoteLine? previous;
  final sections = lines
      .skip(1)
      .any(
        (l) =>
            l.attrs['header'] == 2 ||
            (l.attrs.isEmpty && _major.hasMatch(lineText(l.body).trim())),
      );
  final last = lines.lastIndexWhere((l) => lineText(l.body).trim().isNotEmpty);
  for (var i = 0; i < lines.length; i++) {
    final line = _inferBlock(
      lines[i],
      first: previous == null,
      hasBody: i < last,
      hasSections: sections,
    );
    if (line.attrs.isEmpty && lineText(line.body).trim().isEmpty) {
      gap = true;
      continue;
    }
    if (gap && previous != null) {
      final before = previous.attrs, after = line.attrs;
      // Quill headings already have their own margins. Keep lists compact.
      if (!before.containsKey('header') &&
          !after.containsKey('header') &&
          !(before.containsKey('list') && after.containsKey('list'))) {
        out.insert('\n');
      }
    }
    gap = false;
    for (final op in line.body.toList()) {
      final value = op.data;
      if (value is String &&
          !line.attrs.containsKey('code-block') &&
          op.attributes?['code'] != true &&
          op.attributes?['link'] == null) {
        var cleaned = value
            .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
            .replaceAll(RegExp(r'[ \t]+(?=[，。；：！？、])'), '')
            .replaceAll(RegExp(r'(?<=[，。；：！？、])[ \t]+(?=[\u3400-\u9fff])'), '');
        if (line.attrs.containsKey('header') ||
            line.attrs.containsKey('list') ||
            line.attrs.containsKey('blockquote')) {
          cleaned = cleaned.replaceAll(
            RegExp(
              r'(?<=[\u3400-\u9fff])(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])(?=[\u3400-\u9fff])',
            ),
            ' ',
          );
        }
        if (cleaned.isNotEmpty) out.insert(cleaned, op.attributes);
      } else {
        out.push(op);
      }
    }
    out.insert('\n', line.attrs.isEmpty ? null : line.attrs);
    previous = line;
  }
  if (out.isEmpty) out.insert('\n');
  return out;
}

// Quill requires a terminal newline. Diffing repeated newlines together can
// make undo insert trailing blank lines beyond the document's last node.
Delta noteFormatPatch(Delta source) {
  final target = formattedNote(source);
  int end(Delta d) => d.toList().fold<int>(-1, (n, op) => n + op.length!);
  final limit = end(source);
  final patch = source.slice(0, limit).diff(target.slice(0, end(target)));
  final attrs = Delta.diffAttributes(
    source.last.attributes,
    target.last.attributes,
  );
  if (attrs != null && attrs.isNotEmpty) {
    final used = patch
        .toList()
        .where((op) => !op.isInsert)
        .fold<int>(0, (n, op) => n + op.length!);
    if (used < limit) patch.retain(limit - used);
    patch.retain(1, attrs);
  }
  return patch;
}
