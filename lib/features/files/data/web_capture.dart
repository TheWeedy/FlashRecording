import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:html2md/html2md.dart' as html2md;
import 'package:reader_mode/reader_mode.dart' as reader_mode;

import '../../../app_info.dart';
import '../../../utils/storage/knowledge_files.dart';

typedef CapturedWebpage = ({String title, String markdown, String plainText});
typedef SharedWebpageText = ({String url, String title});

Future<String> download(HttpClient client, String url) async {
  final attempts = [
    (userAgent: 'RecordMyTime/$appVersion', referer: Uri.parse(url).origin),
    (
      userAgent:
          'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Version/4.0 Chrome/120.0.0.0 Mobile Safari/537.36 '
          'MicroMessenger/8.0.47',
      referer: 'https://mp.weixin.qq.com/',
    ),
  ];
  FileLibraryException? lastError;
  for (final profile in attempts) {
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.userAgentHeader, profile.userAgent);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'text/html,application/xhtml+xml',
      );
      request.headers.set(
        HttpHeaders.acceptLanguageHeader,
        'zh-CN,zh;q=0.9,en;q=0.7',
      );
      request.headers.set(HttpHeaders.refererHeader, profile.referer);
      final response = await request.close();
      if (response.headers.contentType?.mimeType == 'application/pdf' ||
          response.headers.contentType?.primaryType == 'image') {
        throw const FileLibraryException(
          'This link points to a file, not an HTML page.',
        );
      }
      final html = await response.transform(utf8.decoder).join();
      if (response.statusCode >= 200 && response.statusCode < 300) {
        if (_looksBlockedPage(html)) {
          lastError = const FileLibraryException(
            'The webpage appears to be blocked by anti-bot protection.',
          );
          continue;
        }
        return html;
      }
      lastError = FileLibraryException(
        'Webpage download failed with status ${response.statusCode}.',
      );
    } on SocketException {
      lastError = const FileLibraryException('Could not reach this webpage.');
    }
  }
  throw lastError ?? const FileLibraryException('Webpage download failed.');
}

Future<CapturedWebpage> capture({
  required String html,
  required String url,
  String? titleOverride,
  String? statusOverride,
}) async {
  reader_mode.Article? article;
  try {
    article = reader_mode.parse(html, baseUri: url);
  } catch (_) {
    article = null;
  }

  final document = html_parser.parse(html);
  final fallbackTitle = document.querySelector('title')?.text.trim();
  final title = (titleOverride?.trim().isNotEmpty ?? false)
      ? titleOverride!.trim()
      : (article?.title.trim().isNotEmpty ?? false)
      ? article!.title.trim()
      : (fallbackTitle?.isNotEmpty ?? false)
      ? fallbackTitle!
      : Uri.parse(url).host;
  final contentHtml = (article?.content.trim().isNotEmpty ?? false)
      ? article!.content
      : html;
  final markdownBody = html2md.convert(
    contentHtml,
    styleOptions: {
      'headingStyle': 'atx',
      'bulletListMarker': '-',
      'codeBlockStyle': 'fenced',
      'linkStyle': 'inlined',
    },
    ignore: const ['script', 'style', 'nav', 'footer'],
  );
  final plainText = (article?.textContent.trim().isNotEmpty ?? false)
      ? article!.textContent
      : html_parser.parse(contentHtml).body?.text.trim() ??
            document.body?.text.trim() ??
            '';
  final excerpt = article?.excerpt?.trim() ?? '';
  final capturedAt = DateTime.now().toIso8601String();
  final status =
      statusOverride ?? (article == null ? 'fallback' : 'readability');
  final markdown =
      '''
---
title: ${jsonEncode(title)}
source: $url
captured_at: $capturedAt
capture_status: $status
tags: []
---

# $title

${excerpt.isEmpty ? '' : '> $excerpt\n\n'}
$markdownBody
''';
  return (title: title, markdown: markdown, plainText: plainText);
}

CapturedWebpage fallback({
  required String url,
  required String reason,
  String? titleOverride,
}) {
  final host = Uri.tryParse(url)?.host ?? url;
  final title = (titleOverride?.trim().isNotEmpty ?? false)
      ? titleOverride!.trim()
      : host;
  final capturedAt = DateTime.now().toIso8601String();
  final body =
      'This webpage could not be downloaded as Markdown.\n\n'
      'Reason: $reason\n\n'
      'You can still keep the source URL here, or copy the article text from the original app and add it as text.';
  return (
    title: title,
    plainText: body,
    markdown:
        '''
---
title: ${jsonEncode(title)}
source: $url
captured_at: $capturedAt
capture_status: failed
tags: []
---

# $title

$body
''',
  );
}

String normalizeUrl(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    throw const FileLibraryException('Enter a webpage URL first.');
  }
  final candidate =
      trimmed.startsWith(RegExp('https?://', caseSensitive: false))
      ? trimmed
      : 'https://$trimmed';
  final uri = Uri.parse(candidate);
  if (!uri.hasScheme || uri.host.isEmpty) {
    throw const FileLibraryException('Enter a valid webpage URL.');
  }
  return uri.toString();
}

SharedWebpageText? parseShared(String value) {
  final match = RegExp(
    r'(?:https?://|www\.)[^\s<>"，。！？、]+',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) {
    return null;
  }
  var url = match.group(0)!.trim();
  while (url.isNotEmpty &&
      RegExp(r'[，。！？；、,.!?;\]}>》」』]').hasMatch(url[url.length - 1])) {
    url = url.substring(0, url.length - 1);
  }
  if (url.endsWith(')') &&
      ')'.allMatches(url).length > '('.allMatches(url).length) {
    url = url.substring(0, url.length - 1);
  }
  if (url.isEmpty) {
    return null;
  }
  final title = [
    value.substring(0, match.start),
    value.substring(match.end).replaceFirst(RegExp(r'^[，。！？；、》」』\s]+'), ''),
  ].join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (url.toLowerCase().startsWith('www.')) url = 'https://$url';
  return (url: url, title: title);
}

bool hasEnoughText(CapturedWebpage captured) {
  final compact = captured.plainText.replaceAll(RegExp(r'\s+'), '').trim();
  if (compact.length >= 60) {
    return true;
  }
  final markdownText = captured.markdown
      .replaceAll(RegExp(r'---[\s\S]*?---'), '')
      .replaceAll(RegExp(r'[#>*`\-\[\]()]'), '')
      .replaceAll(RegExp(r'\s+'), '')
      .trim();
  return markdownText.length >= 60;
}

bool _looksBlockedPage(String html) {
  final lower = html.toLowerCase();
  return lower.contains('环境异常') ||
      lower.contains('访问过于频繁') ||
      lower.contains('verify') && lower.contains('wechat') ||
      lower.contains('当前环境异常') ||
      lower.contains('请在微信客户端打开');
}
