import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:syncfusion_flutter_pdf/pdf.dart' as syncfusion_pdf;

import '../../../utils/storage/knowledge_files.dart';
import 'ocr_engine.dart';
import 'ocr_input_policy.dart';
import 'ocr_layout.dart';

enum ImageOcrLanguageMode { chineseEnglish, japaneseEnglish, englishOnly }

const sharedOcrFailure = 'Background OCR failed. Try updating OCR.';
bool get supportsImageOcr => Platform.isAndroid || Platform.isIOS;

Future<ExtractedPdf> extractPdf(
  File file,
  String title, {
  bool shared = false,
}) async {
  final pages = await Isolate.run(() => readPdfPages(file));
  final selectable = _selectableMarkdown(file, title, pages);
  if (!supportsImageOcr ||
      pages.isNotEmpty && pages.every((s) => s.isNotEmpty)) {
    if (shared && selectable.failed) {
      throw const FileLibraryException(sharedOcrFailure);
    }
    return selectable;
  }

  final capturedAt = DateTime.now().toIso8601String();
  pdfx.PdfDocument? document;
  final pageSections = <String>[];
  final plainTextParts = <String>[];
  final failures = <String>[];
  try {
    document = await pdfx.PdfDocument.openFile(file.path);
    final directory = await KnowledgeFiles.directory('pdf_pages');
    for (var pageNumber = 1; pageNumber <= document.pagesCount; pageNumber++) {
      final text = pages.elementAtOrNull(pageNumber - 1) ?? '';
      if (text.isNotEmpty) {
        pageSections.add('## Page $pageNumber\n\n$text');
        plainTextParts.add(text);
        continue;
      }
      pdfx.PdfPage? page;
      File? pageImageFile;
      try {
        page = await document.getPage(pageNumber);
        final renderScale = pdfOcrScale(page.width, page.height);
        final rendered = await page.render(
          width: page.width * renderScale,
          height: page.height * renderScale,
          format: pdfx.PdfPageImageFormat.jpeg,
          quality: 95,
        );
        if (rendered == null) {
          throw const FileLibraryException('Render returned empty image');
        }
        pageImageFile = File(
          p.join(
            directory.path,
            '${p.basenameWithoutExtension(file.path)}_page_$pageNumber.jpg',
          ),
        );
        await pageImageFile.writeAsBytes(rendered.bytes, flush: true);
        final extracted = await extractImage(
          pageImageFile,
          '$title - page $pageNumber',
          screenshot: false,
          shared: shared,
          languageMode: ImageOcrLanguageMode.chineseEnglish,
        );
        final pageText = extracted.hasText ? extracted.plainText.trim() : '';
        final body = pageText.isEmpty
            ? 'No text was recognized on this page.'
            : pageText;
        pageSections.add('## Page $pageNumber\n\n$body');
        if (pageText.isNotEmpty) plainTextParts.add(pageText);
      } catch (error) {
        failures.add('page $pageNumber: $error');
        pageSections.add(
          '## Page $pageNumber\n\nText recognition failed on this page.',
        );
      } finally {
        await page?.close().catchError((_) {});
        if (pageImageFile != null) {
          await _deleteIfExists(pageImageFile.path);
        }
      }
    }

    if (shared && plainTextParts.isEmpty) {
      final fallback = selectable;
      if (fallback.hasText) return fallback;
      if (failures.isNotEmpty || fallback.failed) {
        throw const FileLibraryException(sharedOcrFailure);
      }
    }
    final pageCount = document.pagesCount;
    final body = pageSections.isEmpty
        ? 'No text was recognized in this PDF.'
        : pageSections.join('\n\n');
    final failureBlock = failures.isEmpty
        ? ''
        : '\n\n> OCR warnings: ${failures.join(' | ')}';
    return ExtractedPdf(
      hasText: plainTextParts.isNotEmpty,
      plainText: plainTextParts.isEmpty ? body : plainTextParts.join('\n\n'),
      markdown:
          '''
---
title: ${jsonEncode(title)}
source_file: ${jsonEncode(file.path)}
captured_at: $capturedAt
page_count: $pageCount
pdf_capture_mode: ${selectable.hasText ? 'mixed' : 'page_image_ocr'}
ocr_status: ${plainTextParts.isEmpty ? 'empty' : 'recognized'}
scripts: [chinese, latin]
tags: []
---

# $title

$body$failureBlock
''',
    );
  } on FileLibraryException {
    rethrow;
  } catch (error) {
    final fallback = selectable;
    if (shared && !fallback.hasText) {
      throw const FileLibraryException(sharedOcrFailure);
    }
    return ExtractedPdf(
      failed: fallback.failed,
      hasText: fallback.hasText,
      plainText: fallback.plainText,
      markdown: fallback.markdown.replaceFirst(
        'tags: []',
        'pdf_image_ocr_error: ${jsonEncode('$error')}\ntags: []',
      ),
    );
  } finally {
    await document?.close().catchError((_) {});
  }
}

/// A position is retained for every page, including scans. Page indices in
/// Syncfusion start at zero; pdfx and the user-facing headings start at one.
Future<List<String>> readPdfPages(File file) async {
  syncfusion_pdf.PdfDocument? document;
  try {
    document = syncfusion_pdf.PdfDocument(inputBytes: await file.readAsBytes());
    final extractor = syncfusion_pdf.PdfTextExtractor(document);
    return List.generate(document.pages.count, (index) {
      try {
        final text = extractor
            .extractText(
              startPageIndex: index,
              endPageIndex: index,
              layoutText: true,
            )
            .replaceAll('\u0000', '')
            .trim();
        return RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)
            ? text
            : '';
      } catch (_) {
        return '';
      }
    });
  } catch (_) {
    return const [];
  } finally {
    document?.dispose();
  }
}

ExtractedPdf _selectableMarkdown(File file, String title, List<String> pages) {
  final text = pages.where((s) => s.isNotEmpty).join('\n\n');
  final body = pages.isEmpty
      ? 'Could not extract text from this PDF.'
      : [
          for (final (index, value) in pages.indexed)
            '## Page ${index + 1}\n\n${value.isEmpty ? 'No selectable text was found on this page.' : value}',
        ].join('\n\n');
  return ExtractedPdf(
    failed: pages.isEmpty,
    hasText: text.isNotEmpty,
    plainText: text.isEmpty ? body : text,
    markdown:
        '''---
title: ${jsonEncode(title)}
source_file: ${jsonEncode(file.path)}
captured_at: ${DateTime.now().toIso8601String()}
page_count: ${pages.isEmpty ? 'unknown' : pages.length}
pdf_capture_mode: ${pages.isEmpty ? 'failed' : 'selectable_text'}
tags: []
---

# $title

$body
''',
  );
}

Future<ExtractedOcr> extractImage(
  File file,
  String title, {
  required ImageOcrLanguageMode languageMode,
  bool screenshot = true,
  bool preserveTitle = false,
  bool shared = false,
  OcrReview? review,
}) async {
  final worker = shared || Platform.isAndroid
      ? const MethodChannel('recordmytime/share_ocr')
      : null;
  final timer = Stopwatch()..start();
  final engine = screenshot ? await loadOcrEngine() : OcrEngine.fast;
  final capturedAt = DateTime.now().toIso8601String();
  final directory = await KnowledgeFiles.directory('ocr_tiles');
  final (decoded, tiles) = await _prepareOcrTiles(file, directory);
  final imageWidth = decoded?.width;
  final imageHeight = decoded?.height;
  final usingTiles = tiles.length > 1 || tiles.first.file.path != file.path;
  final scripts = switch (languageMode) {
    ImageOcrLanguageMode.chineseEnglish => <TextRecognitionScript>[
      TextRecognitionScript.chinese,
      TextRecognitionScript.latin,
    ],
    ImageOcrLanguageMode.japaneseEnglish => <TextRecognitionScript>[
      TextRecognitionScript.japanese,
      TextRecognitionScript.latin,
    ],
    ImageOcrLanguageMode.englishOnly => <TextRecognitionScript>[
      TextRecognitionScript.latin,
    ],
  };
  final scriptNames = scripts.map((script) => script.name).toList();
  final lines = <OcrLine>[];
  final latinFixes = <int, String>{};
  final failures = <String>[];
  // Keep a last-resort copy of engine output when layout data is missing
  // or the screenshot filter removes every line. Use only one script per tile.
  final rawByTile = <int, String>{};
  var recognizedTiles = 0;
  var blockSerial = 0;
  try {
    for (var scriptIndex = 0; scriptIndex < scripts.length; scriptIndex++) {
      final script = scripts[scriptIndex];
      final isPrimaryScript = scriptIndex == 0;
      final recognizer = TextRecognizer(script: script);
      try {
        for (final tile in tiles) {
          late final RecognizedText recognized;
          try {
            final input = InputImage.fromFilePath(tile.file.path);
            if (worker == null) {
              recognized = await recognizer.processImage(input);
            } else {
              final result = await worker
                  .invokeMapMethod<dynamic, dynamic>(
                    'vision#startTextRecognizer',
                    {
                      'id': recognizer.id,
                      'imageData': input.toJson(),
                      'script': script.index,
                    },
                  )
                  .timeout(const Duration(seconds: 45));
              final raw = result?['text'];
              if (raw is String && _hasOcrText(raw)) {
                rawByTile.putIfAbsent(tile.top, () => raw.trim());
              }
              recognized = RecognizedText.fromJson(result!);
            }
          } catch (error) {
            failures.add('${script.name} at y=${tile.top}: $error');
            continue;
          }
          recognizedTiles++;
          if (shared && _hasOcrText(recognized.text)) {
            rawByTile.putIfAbsent(tile.top, () => recognized.text.trim());
          }
          for (final block in recognized.blocks) {
            final currentBlock = blockSerial++;
            for (final line in block.lines) {
              final cleaned = _cleanOcrLine(
                spaceOcrElements(
                  line.text,
                  line.elements.map(
                    (element) => (
                      text: element.text,
                      left: element.boundingBox.left,
                      right: element.boundingBox.right,
                    ),
                  ),
                  line.boundingBox.height,
                ),
              );
              if (cleaned.isEmpty || _isLikelyOcrNoiseLine(cleaned)) {
                continue;
              }
              final left = line.boundingBox.left / tile.scale;
              final top = tile.top + line.boundingBox.top / tile.scale;
              final right = line.boundingBox.right / tile.scale;
              final bottom = tile.top + line.boundingBox.bottom / tile.scale;
              if (!isPrimaryScript) {
                final overlap = _overlappingOcrLine(
                  lines,
                  left: left,
                  top: top,
                  right: right,
                  bottom: bottom,
                );
                if (overlap != null) {
                  if (engine != OcrEngine.fast) {
                    final primary = lines[overlap];
                    final corrected = fuseLatin(
                      primary.text,
                      cleaned,
                      ((left + right) / 2 - primary.left) /
                          math.max(1.0, primary.right - primary.left),
                    );
                    if (corrected != primary.text) {
                      latinFixes[overlap] = corrected;
                    }
                  }
                  continue;
                }
                if (!_isUsefulSupplementalOcrLine(cleaned)) continue;
              }
              lines.add(
                OcrLine(
                  text: cleaned,
                  left: left,
                  top: top,
                  right: right,
                  bottom: bottom,
                  blockIndex: currentBlock,
                ),
              );
            }
          }
        }
      } catch (error) {
        failures.add('${script.name}: $error');
      } finally {
        final close = worker == null
            ? recognizer.close()
            : worker.invokeMethod<void>('vision#closeTextRecognizer', {
                'id': recognizer.id,
              });
        await close.timeout(const Duration(seconds: 5)).catchError((_) {});
      }
    }
  } finally {
    if (usingTiles) {
      for (final tile in tiles) {
        await _deleteIfExists(tile.file.path);
      }
    }
  }
  List<String> paragraphs(List<OcrLine> source) => _reconstructOcrParagraphs(
    source,
    imageWidth: imageWidth,
    screenshot: screenshot,
  );
  final original = review == null ? null : paragraphs(lines);
  for (final entry in latinFixes.entries) {
    final line = lines[entry.key];
    lines[entry.key] = OcrLine(
      text: entry.value,
      left: line.left,
      top: line.top,
      right: line.right,
      bottom: line.bottom,
      blockIndex: line.blockIndex,
    );
  }
  var engines = await refineOcr(file, lines, engine);
  var parts = await _layoutOcrInWorker(lines, imageWidth, screenshot);
  if (parts.isEmpty && rawByTile.isNotEmpty) {
    final orderedTiles = rawByTile.keys.toList()..sort();
    parts = {for (final top in orderedTiles) rawByTile[top]!}.toList();
  }
  if (shared &&
      parts.isEmpty &&
      (recognizedTiles == 0 || failures.isNotEmpty)) {
    throw const FileLibraryException(sharedOcrFailure);
  }
  timer.stop();
  if (review != null && original != null) {
    if (parts.isEmpty) {
      throw const FileLibraryException('No text was recognized in this image.');
    }
    final useEnhanced = await review(
      original.join('\n\n'),
      parts.join('\n\n'),
      engines,
      timer.elapsedMilliseconds,
    );
    if (useEnhanced == null) throw const OcrCancelled();
    if (!useEnhanced) {
      parts = original;
      engines = 'ML Kit';
    }
  }
  final heading = preserveTitle || parts.isEmpty
      ? title
      : _titleFromOcr(ocrHeadline(parts, ''), title);
  final body = parts.isEmpty
      ? 'No text was recognized in this image.'
      : parts.join('\n\n');
  final status = parts.isEmpty ? 'empty' : 'recognized';
  final failureBlock = failures.isEmpty
      ? ''
      : '\n\n> OCR warnings: ${failures.join(' | ')}';
  return ExtractedOcr(
    hasText: parts.isNotEmpty,
    suggestedTitle: heading,
    plainText: body,
    markdown:
        '''
---
title: ${jsonEncode(heading)}
source_file: ${jsonEncode(file.path)}
captured_at: $capturedAt
image_size: ${imageWidth == null || imageHeight == null ? 'unknown' : '${imageWidth}x$imageHeight'}
ocr_tiles: ${tiles.length}
ocr_engine: $engines
ocr_ms: ${timer.elapsedMilliseconds}
ocr_status: $status
scripts: [${scriptNames.join(', ')}]
tags: []
---

# $heading

${parts.isEmpty ? body : ocrMarkdownBody(parts, heading)}$failureBlock
''',
  );
}

Future<(({int width, int height})?, List<_OcrTile>)> _prepareOcrTiles(
  File file,
  Directory directory,
) => Isolate.run(() async {
  final image = await _decodeImageInfo(file);
  final result = image == null
      ? [_OcrTile(file: file, top: 0, height: 0, scale: 1.0)]
      : await _buildOcrTileFiles(file, image, directory);
  return (
    image == null ? null : (width: image.width, height: image.height),
    result,
  );
});

Future<List<String>> _layoutOcrInWorker(
  List<OcrLine> lines,
  int? width,
  bool screenshot,
) => Isolate.run(
  () => _reconstructOcrParagraphs(
    lines,
    imageWidth: width,
    screenshot: screenshot,
  ),
);

Future<img.Image?> _decodeImageInfo(File file) async {
  try {
    return img.decodeImage(await file.readAsBytes());
  } catch (_) {
    return null;
  }
}

Future<List<_OcrTile>> _buildOcrTileFiles(
  File file,
  img.Image image,
  Directory directory,
) async {
  const longImageHeightThreshold = 4096;
  const longImageRatioThreshold = 4.0;
  const tileHeight = 2560;
  const tileOverlap = 240;
  final scale = ocrImageScale(image.width, image.height);
  final sourceTileHeight = (tileHeight / scale).floor();
  final sourceTileOverlap = (tileOverlap / scale).ceil();
  final isLongImage =
      image.height > longImageHeightThreshold ||
      image.height / image.width > longImageRatioThreshold;
  if (!isLongImage && scale == 1.0) {
    return [_OcrTile(file: file, top: 0, height: image.height, scale: 1.0)];
  }

  final tiles = <_OcrTile>[];
  var top = 0;
  final runId = DateTime.now().microsecondsSinceEpoch;
  var index = 0;
  while (top < image.height) {
    final height = (image.height - top).clamp(1, sourceTileHeight).toInt();
    var tile = img.copyCrop(
      image,
      x: 0,
      y: top,
      width: image.width,
      height: height,
    );
    if (scale > 1) {
      tile = img.copyResize(
        tile,
        width: (tile.width * scale).round(),
        height: (height * scale).round(),
        interpolation: img.Interpolation.linear,
      );
    }
    final tileFile = File(
      p.join(
        directory.path,
        '${p.basenameWithoutExtension(file.path)}_${runId}_${index++}.png',
      ),
    );
    await tileFile.writeAsBytes(img.encodePng(tile));
    tiles.add(_OcrTile(file: tileFile, top: top, height: height, scale: scale));
    if (top + sourceTileHeight >= image.height) {
      break;
    }
    top += sourceTileHeight - sourceTileOverlap;
  }
  return tiles;
}

bool _hasOcrText(String value) =>
    RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(value);

String _cleanOcrLine(String value) =>
    value.replaceAll(RegExp(r'\s+'), ' ').trim();

List<String> _reconstructOcrParagraphs(
  List<OcrLine> rawLines, {
  required int? imageWidth,
  required bool screenshot,
}) {
  final lines = rawLines.toList()
    ..sort((a, b) {
      final topCompare = a.top.compareTo(b.top);
      if (topCompare != 0) {
        return topCompare;
      }
      return a.left.compareTo(b.left);
    });
  final deduped = <OcrLine>[];
  for (final line in lines) {
    if (deduped.any(
      (existing) =>
          sameOcrRegion(
            existing.left,
            existing.top,
            existing.right,
            existing.bottom,
            line.left,
            line.top,
            line.right,
            line.bottom,
          ) &&
          (_ocrDedupeKey(existing.text) == _ocrDedupeKey(line.text) ||
              _isSimilarOcrText(existing.text, line.text)),
    )) {
      continue;
    }
    deduped.add(line);
  }
  if (deduped.isEmpty) {
    return const [];
  }

  final rows = orderedOcrRows(deduped, screenshot: screenshot);
  final heights =
      rows.map((line) => math.max(1.0, line.bottom - line.top)).toList()
        ..sort();
  final medianHeight = heights[heights.length ~/ 2];
  final paragraphs = <String>[];
  var current = rows.first.text;
  var previous = rows.first;
  for (final line in rows.skip(1)) {
    final header =
        screenshot && (ocrSourceRow(previous.text) || ocrSourceRow(line.text));
    final lead =
        screenshot &&
        !ocrSourceRow(previous.text) &&
        (paragraphs.isEmpty ||
            (paragraphs.length == 1 && ocrSourceRow(paragraphs.first))) &&
        current == previous.text &&
        previous.text.runes.length >= 5 &&
        previous.text.runes.length <= 42 &&
        !_startsStructuredLine(previous.text) &&
        (previous.height > line.height * 1.1 ||
            (imageWidth != null &&
                previous.right - previous.left < imageWidth * .81 &&
                line.right - line.left > imageWidth * .82));
    if (header ||
        lead ||
        _shouldStartOcrParagraph(
          previous,
          line,
          medianHeight: medianHeight,
          imageWidth: imageWidth,
        )) {
      paragraphs.add(current.trim());
      current = line.text;
    } else {
      current = _joinOcrLines(current, line.text);
    }
    previous = line;
  }
  paragraphs.add(current.trim());
  return paragraphs
      .where((part) => part.isNotEmpty)
      .map(formatOcrParagraph)
      .toList();
}

bool _shouldStartOcrParagraph(
  OcrLine previous,
  OcrLine current, {
  required double medianHeight,
  required int? imageWidth,
}) {
  final verticalGap = current.top - previous.bottom;
  final previousEnds = _endsSentence(previous.text);
  if (verticalGap < -medianHeight * .5 ||
      verticalGap > medianHeight * 2.0 + 12) {
    return true;
  }
  if (_startsStructuredLine(current.text)) {
    return true;
  }
  final width = imageWidth?.toDouble() ?? 0;
  final indentDelta = current.left - previous.left;
  if (width > 0 &&
      indentDelta > math.max(36, width * 0.045) &&
      (previousEnds || verticalGap > medianHeight * 1.5)) {
    return true;
  }
  if (previous.blockIndex != current.blockIndex &&
      previousEnds &&
      verticalGap > medianHeight * 0.85) {
    return true;
  }
  if (_looksLikeStandaloneHeading(previous.text) &&
      verticalGap > medianHeight * 1.2 &&
      current.left <= previous.left + math.max(28, (imageWidth ?? 0) * 0.035)) {
    return true;
  }
  return false;
}

bool _startsStructuredLine(String value) {
  final trimmed = value.trim();
  return RegExp(
    r'^([\-•●▪▫*]|\d+[.．、)](?!\d)|[一二三四五六七八九十]+[、.])',
  ).hasMatch(trimmed);
}

bool _endsSentence(String value) =>
    RegExp(r'''[。！？!?；;：:]["'”’」』）)]?$''').hasMatch(value.trim());

bool _looksLikeStandaloneHeading(String value) {
  final compact = value.trim();
  return compact.length <= 18 &&
      !RegExp(r'[，,。.!！？?；;：:]$').hasMatch(compact) &&
      RegExp(r'[\u4e00-\u9fffA-Za-z]').hasMatch(compact);
}

String _joinOcrLines(String previous, String current) {
  final left = previous.trimRight();
  final right = current.trimLeft();
  if (left.isEmpty) {
    return right;
  }
  if (right.isEmpty) {
    return left;
  }
  if (left.endsWith('-') && _isLatinTextBoundary(left, right)) {
    return '${left.substring(0, left.length - 1)}$right';
  }
  if (_isCjkTextBoundary(left, right)) {
    return '$left$right';
  }
  if (RegExp(r'[\s\(（「『《]$').hasMatch(left) ||
      RegExp(r'^[，。！？；：,.!?;:)\]）】》」』]').hasMatch(right)) {
    return '$left$right';
  }
  return '$left $right';
}

bool _isCjkTextBoundary(String left, String right) {
  final leftChar = _lastRune(left);
  final rightChar = _firstRune(right);
  return RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').hasMatch(leftChar) ||
      RegExp(r'[\u4e00-\u9fff\u3040-\u30ff]').hasMatch(rightChar);
}

bool _isLatinTextBoundary(String left, String right) {
  final leftChar = _lastRune(left);
  final rightChar = _firstRune(right);
  return RegExp(r'[A-Za-z]').hasMatch(leftChar) &&
      RegExp(r'[A-Za-z]').hasMatch(rightChar);
}

String _firstRune(String value) => String.fromCharCode(value.runes.first);

String _lastRune(String value) => String.fromCharCode(value.runes.last);

bool _isUsefulSupplementalOcrLine(String line) {
  final compact = line.replaceAll(RegExp(r'\s+'), '');
  if (RegExp(r'https?://|www\.|@[A-Za-z0-9._-]+').hasMatch(line)) {
    return true;
  }
  final cjkCount = RegExp(
    r'[\u4e00-\u9fff\u3040-\u30ff]',
  ).allMatches(compact).length;
  if (cjkCount > 0) {
    return false;
  }
  final latinCount = RegExp(r'[A-Za-z]').allMatches(compact).length;
  final digitCount = RegExp(r'\d').allMatches(compact).length;
  final validCount = latinCount + digitCount;
  // Recover standalone model identifiers and measurements missed by
  // the primary recognizer, still subject to spatial overlap checks.
  if (RegExp(
    r'^(?:[A-Za-z]{1,6}[-_]?\d{3,}[A-Za-z]{0,3}|\d+(?:[.]\d+)?(?:[kMG]?Hz|[mk]?W|m?V|m?A))$',
    caseSensitive: false,
  ).hasMatch(compact)) {
    return true;
  }
  if (validCount < 4) {
    return false;
  }
  final punctuationCount = RegExp(
    r'''[^A-Za-z0-9\s]''',
  ).allMatches(compact).length;
  final length = math.max(1, compact.runes.length);
  return latinCount / validCount >= 0.55 && punctuationCount / length < 0.28;
}

int? _overlappingOcrLine(
  List<OcrLine> lines, {
  required double left,
  required double top,
  required double right,
  required double bottom,
}) {
  final width = math.max(1.0, right - left);
  final height = math.max(1.0, bottom - top);
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final overlapLeft = math.max(left, line.left);
    final overlapRight = math.min(right, line.right);
    final overlapTop = math.max(top, line.top);
    final overlapBottom = math.min(bottom, line.bottom);
    final overlapWidth = overlapRight - overlapLeft;
    final overlapHeight = overlapBottom - overlapTop;
    if (overlapWidth <= 0 || overlapHeight <= 0) {
      continue;
    }
    final lineWidth = math.max(1.0, line.right - line.left);
    final lineHeight = math.max(1.0, line.bottom - line.top);
    final horizontalRatio = overlapWidth / math.min(width, lineWidth);
    final verticalRatio = overlapHeight / math.min(height, lineHeight);
    if (horizontalRatio > 0.45 && verticalRatio > 0.55) {
      return i;
    }
  }
  return null;
}

bool _isLikelyOcrNoiseLine(String line) {
  final compact = line.replaceAll(' ', '');
  if (meaningfulShortOcrText(compact)) return false;
  if (compact.isEmpty) {
    return true;
  }
  if (compact.length <= 2 &&
      !RegExp(r'[\u4e00-\u9fffA-Za-z0-9]').hasMatch(compact)) {
    return true;
  }
  if (compact.runes.length == 1) {
    return true;
  }
  if (RegExp(r'^\d{1,2}[:：]\d{2}[oO0Il1|]{1,8}$').hasMatch(compact)) {
    return true;
  }
  final lower = compact.toLowerCase();
  final fileUiHits = [
    'kb',
    'mb',
    'pdf',
    'jpg',
    'jpeg',
    'png',
    'app',
    'com.tencent',
    'screenshot',
  ].where(lower.contains).length;
  final hasTime = RegExp(r'^\<?\d{1,2}[:：]\d{2}').hasMatch(compact);
  if (hasTime && fileUiHits >= 1) {
    return true;
  }
  if (fileUiHits >= 3 && compact.length < 120) {
    return true;
  }

  final validMatches = RegExp(
    r'[\u4e00-\u9fff\u3040-\u30ffA-Za-z0-9]',
  ).allMatches(compact).length;
  final punctuationMatches = RegExp(
    r'''[^\u4e00-\u9fff\u3040-\u30ffA-Za-z0-9\s]''',
  ).allMatches(compact).length;
  final length = compact.runes.length;
  final validRatio = validMatches / length;
  final punctuationRatio = punctuationMatches / length;
  if (hasTime && (fileUiHits >= 1 || punctuationRatio > 0.22)) {
    return true;
  }
  if (RegExp(r'\d+(\.\d+)?(kb|mb|gb)').hasMatch(lower) && fileUiHits >= 1) {
    return true;
  }
  if (length >= 24 && validRatio < 0.42 && punctuationRatio > 0.32) {
    return true;
  }

  final mojibakeHits = RegExp(
    r'[ÅÄÃÕÊËÆØÐÞðþŁłŽžİı]',
  ).allMatches(compact).length;
  if (length >= 18 && mojibakeHits >= 2 && punctuationRatio > 0.18) {
    return true;
  }
  return false;
}

String _ocrDedupeKey(String value) {
  return value
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll(
        RegExp(r'''[，。、“”‘’：:；;,.!?！？()\[\]{}<>《》\-_/\\|"'`~·]'''),
        '',
      )
      .trim();
}

bool _isSimilarOcrText(String a, String b) {
  final left = _ocrDedupeKey(a);
  final right = _ocrDedupeKey(b);
  if (left.length < 12 || right.length < 12) {
    return false;
  }
  final longer = math.max(left.runes.length, right.runes.length);
  if ((left.runes.length - right.runes.length).abs() >
      math.max(2, longer * 0.18)) {
    return false;
  }
  return _boundedEditDistance(left, right, 2) <= 2;
}

int _boundedEditDistance(String a, String b, int maxDistance) {
  final left = a.runes.toList();
  final right = b.runes.toList();
  if ((left.length - right.length).abs() > maxDistance) {
    return maxDistance + 1;
  }
  var previous = List<int>.generate(right.length + 1, (index) => index);
  for (var i = 1; i <= left.length; i++) {
    final current = List<int>.filled(right.length + 1, 0);
    current[0] = i;
    var rowMin = current[0];
    for (var j = 1; j <= right.length; j++) {
      final substitution =
          previous[j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1);
      final insertion = current[j - 1] + 1;
      final deletion = previous[j] + 1;
      current[j] = math.min(substitution, math.min(insertion, deletion));
      rowMin = math.min(rowMin, current[j]);
    }
    if (rowMin > maxDistance) {
      return maxDistance + 1;
    }
    previous = current;
  }
  return previous.last;
}

String _titleFromOcr(String candidate, String fallback) {
  final cleaned = _cleanOcrTitle(candidate);
  return cleaned.isEmpty ? fallback : cleaned;
}

String _cleanOcrTitle(String value) {
  final cleaned = value
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\-•●▪▫*#]+'), '')
      .trim();
  if (cleaned.length < 2) {
    return '';
  }
  if (_isLikelyOcrNoiseLine(cleaned)) {
    return '';
  }
  return cleaned.runes.length > 42
      ? String.fromCharCodes(cleaned.runes.take(42)).trim()
      : cleaned;
}

Future<void> _deleteIfExists(String path) async {
  if (path.isEmpty) {
    return;
  }
  final file = File(path);
  if (await file.exists()) {
    await file.delete();
  }
}

class ExtractedPdf {
  const ExtractedPdf({
    required this.markdown,
    required this.plainText,
    this.hasText = false,
    this.failed = false,
  });

  final bool hasText;
  final bool failed;

  final String markdown;
  final String plainText;
}

class ExtractedOcr {
  const ExtractedOcr({
    required this.hasText,
    required this.suggestedTitle,
    required this.markdown,
    required this.plainText,
  });

  final bool hasText;
  final String suggestedTitle;
  final String markdown;
  final String plainText;
}

class _OcrTile {
  const _OcrTile({
    required this.file,
    required this.top,
    required this.height,
    required this.scale,
  });

  final File file;
  final int top;
  final int height;
  final double scale;
}
