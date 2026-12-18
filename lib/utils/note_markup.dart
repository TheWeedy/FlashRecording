import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:markdown/markdown.dart' as md;
import 'diary_typography.dart';

part 'ai_note_format.dart';

typedef NoteLine = ({Delta body, Map<String, dynamic> attrs, int offset});
Iterable<NoteLine> noteLines(Delta doc) sync* {
  var body = Delta(), offset = 0;
  for (final op in doc.toList()) {
    if (op.data is! String) {
      body.insert(op.data, op.attributes);
      continue;
    }
    final parts = (op.data as String).split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) {
        yield (body: body, attrs: op.attributes ?? {}, offset: offset);
        offset +=
            body.toList().fold<int>(0, (n, op) => n + (op.length ?? 0)) + 1;
        body = Delta();
      }
      if (parts[i].isNotEmpty) body.insert(parts[i], op.attributes);
    }
  }
}

String lineText(Delta body) =>
    body.toList().map((op) => op.data is String ? op.data : '\uFFFC').join();

const noteTableKey = 'markdownTable';

const inlineMathKey = 'markdownInlineMath';
const equationKey = 'markdownEquation';

String? noteSource(Object? data) {
  if (data is! Map) return null;
  for (final key in [noteTableKey, inlineMathKey, equationKey]) {
    if (data[key] is String) return data[key] as String;
  }
  return null;
}

// A Markdown syntax rather than a global substitution: backtick spans and
// escaped delimiters retain their literal contents.
class MathSyntax extends md.InlineSyntax {
  MathSyntax()
    : super(
        r'\\\(.+?\\\)|\$\$[^\n]+?\$\$|(?<!\$)\$(?![\s$])(?:\\.|[^$\\\n])+?(?<!\s)\$(?![\d$])',
      );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('math', match[0]!));
    return true;
  }
}

class _Highlight extends md.InlineSyntax {
  _Highlight() : super(r'==(?=\S)(.+?)(?<!\s)==');
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('mark', match[1]!));
    return true;
  }
}

String mathBody(String source) {
  final raw = source.trim();
  final n = raw.startsWith(r'$$') || raw.startsWith(r'\') ? 2 : 1;
  return raw.length > 2 * n ? raw.substring(n, raw.length - n).trim() : raw;
}

md.Element? parseNoteTable(String source) {
  final nodes = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    inlineSyntaxes: [MathSyntax()],
    encodeHtml: false,
  ).parseLines(source.split('\n'));
  return nodes.length == 1 &&
          nodes.first is md.Element &&
          (nodes.first as md.Element).tag == 'table'
      ? nodes.first as md.Element
      : null;
}

bool _plain(NoteLine line) =>
    line.attrs.isEmpty &&
    line.body.toList().every(
      (op) => op.data is String && (op.attributes?.isEmpty ?? true),
    );

Delta formattedNote(Delta original, {bool typography = true}) {
  final mathSyntax = MathSyntax();
  final out = Delta(),
      parser = md.Document(
        encodeHtml: false,
        inlineSyntaxes: [mathSyntax, _Highlight(), md.StrikethroughSyntax()],
      );
  final escapedPaste = RegExp(
    r'\\(?:#{1,6}\s|>|\*\\\*|---)',
  ).hasMatch(lineText(original));
  String? fence;
  final fenceStart = RegExp(r'^ {0,3}(`{3,}|~{3,})');
  final markerPattern = RegExp(r'^( *)(#{1,6}|>|[-+*]|\d+[.)])\s+(.*)$');
  final checkPattern = RegExp(r'^\[([ xX])\]\s+(.*)$');
  final input = noteLines(original).toList();
  final lines = typography ? _prepareAnswer(input) : input;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!_plain(line)) {
      for (final op in line.body.toList()) {
        // A restored formula may sit between existing bold runs or embeds.
        // Rebuild just its source span, never reparse surrounding rich text.
        final value = op.data;
        if (value is! String ||
            line.attrs.containsKey('code-block') ||
            op.attributes?['code'] == true ||
            op.attributes?['link'] != null) {
          out.push(op);
          continue;
        }
        var offset = 0;
        for (final match in mathSyntax.pattern.allMatches(value)) {
          if (match.start > 0 && value[match.start - 1] == r'\') continue;
          if (offset < match.start) {
            out.insert(value.substring(offset, match.start), op.attributes);
          }
          out.insert({inlineMathKey: match[0]!});
          offset = match.end;
        }
        if (offset == 0) {
          out.push(op);
        } else if (offset < value.length) {
          out.insert(value.substring(offset), op.attributes);
        }
      }
      out.insert('\n', line.attrs.isEmpty ? null : line.attrs);
      continue;
    }
    var text = lineText(line.body);
    final token = fenceStart.firstMatch(text)?[1];
    if (fence == null && token != null) {
      fence = token;
      continue;
    }
    if (fence != null) {
      if (token != null && token.startsWith(fence) && text.trim() == token) {
        fence = null;
        continue;
      }
      out
        ..insert(text)
        ..insert('\n', {'code-block': true});
      continue;
    }
    final trimmed = text.trim();
    final close = trimmed.startsWith(r'$$')
        ? r'$$'
        : trimmed.startsWith(r'\[')
        ? r'\]'
        : null;
    if (close != null) {
      var end = i;
      if (trimmed.length <= 2 || !trimmed.endsWith(close)) {
        for (var j = i + 1; j < lines.length && _plain(lines[j]); j++) {
          final row = lineText(lines[j].body).trim();
          if (row.isEmpty || fenceStart.hasMatch(row)) break;
          if (row.endsWith(close)) {
            end = j;
            break;
          }
        }
      }
      if (end != i || (trimmed.length > 4 && trimmed.endsWith(close))) {
        final source = lines
            .getRange(i, end + 1)
            .map((l) => lineText(l.body))
            .join('\n');
        if (mathBody(source).isNotEmpty) {
          out
            ..insert({equationKey: source})
            ..insert('\n');
          i = end;
          continue;
        }
      }
    }
    if (text.contains('|') &&
        i + 1 < lines.length &&
        _plain(lines[i + 1]) &&
        RegExp(r'^[ |:\t-]+$').hasMatch(lineText(lines[i + 1].body))) {
      var end = i + 2;
      while (end < lines.length &&
          _plain(lines[end]) &&
          lineText(lines[end].body).contains('|')) {
        end++;
      }
      final source = lines
          .getRange(i, end)
          .map((l) => lineText(l.body))
          .join('\n');
      if (parseNoteTable(source) != null) {
        out
          ..insert({noteTableKey: source})
          ..insert('\n');
        i = end - 1;
        continue;
      }
    }
    if (escapedPaste) {
      text = text
          .replaceFirst(RegExp(r'\\$'), '')
          .replaceFirstMapped(RegExp(r'^(\s*)\\(?=[#>\-])'), (m) => m[1]!)
          .replaceAll(r'\*\*', '**');
    }
    text = text.replaceAll(RegExp(r'&#(?:x20|32);', caseSensitive: false), ' ');
    if (typography) text = _canonicalMarkdown(text);
    final marker = markerPattern.firstMatch(text);
    final block = <String, dynamic>{};
    if (marker != null) {
      final token = marker[2]!;
      text = marker[3]!;
      if (token.startsWith('#')) {
        block['header'] = token.length;
      } else if (token == '>') {
        block['blockquote'] = true;
      } else {
        final depth = marker[1]!.length ~/ 2;
        if (depth > 0) block['indent'] = depth.clamp(1, 8);
        final check = checkPattern.firstMatch(text);
        if (check != null) {
          block['list'] = check[1] == ' ' ? 'unchecked' : 'checked';
          text = check[2]!;
        } else {
          block['list'] = token.length > 1 ? 'ordered' : 'bullet';
        }
      }
    } else if (text.trim().isNotEmpty &&
        i + 1 < lines.length &&
        _plain(lines[i + 1])) {
      final underline = lineText(lines[i + 1].body).trim();
      if (RegExp(r'^(={3,}|-{3,})$').hasMatch(underline)) {
        block['header'] = underline.startsWith('=') ? 1 : 2;
        i++;
      }
    }
    if (RegExp(r'^\s*([-*_])\1{2,}\s*$').hasMatch(text)) {
      text = '────────';
    }
    void emit(md.Node node, Map<String, dynamic> attrs) {
      if (node is md.Text) {
        out.insert(node.textContent, attrs.isEmpty ? null : attrs);
        return;
      }
      if (node is md.Element) {
        if (node.tag == 'math') {
          out.insert({inlineMathKey: node.textContent});
          return;
        }
        if (node.tag == 'img') {
          out.insert(
            '![${node.attributes['alt'] ?? ''}](${node.attributes['src'] ?? ''})',
            attrs.isEmpty ? null : attrs,
          );
          return;
        }
        final style = {...attrs};
        switch (node.tag) {
          case 'del':
            style['strike'] = true;
          case 'mark':
            style['background'] = '#FFE39A';
            style['color'] = '#493500';
          case 'strong':
            style['bold'] = true;
          case 'em':
            style['italic'] = true;
          case 'code':
            style['code'] = true;
          case 'a':
            style['link'] = node.attributes['href'];
        }
        for (final child in node.children ?? <md.Node>[]) {
          emit(child, style);
        }
      }
    }

    if (RegExp(r'[*_`$]|~~|==|\\\(|\[[^\]]+\]\(').hasMatch(text)) {
      for (final node in parser.parseInline(text)) {
        emit(node, {});
      }
    } else if (text.isNotEmpty) {
      out.insert(text);
    }
    out.insert('\n', block.isEmpty ? null : block);
  }
  if (out.isEmpty) out.insert('\n');
  if (!typography) return out;
  final tidy = _tidyBlocks(out);
  return tidy.compose(diaryTypography(tidy));
}
