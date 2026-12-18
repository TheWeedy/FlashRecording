import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:recordmytime/utils/note_export.dart';
import 'package:recordmytime/utils/note_markup.dart';
import 'package:recordmytime/utils/note_media.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'mood, picture and voice retain order after reopening and export as static PNG/PDF',
    () async {
      final doc = Document()..insert(0, '前文\n后文');
      final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAoAAAAGCAIAAAB1kpiRAAAAEUlEQVR4nGNocFDAgxgGrzQAKtc0gbGYep8AAAAASUVORK5CYII=',
      );
      final cards = [
        const DiaryCardData('mood', '平静', mood: 1),
        DiaryCardData('image', '一张照片.png', hash: '1' * 64, size: image.length),
        DiaryCardData('audio', '我的声音.wav', hash: '2' * 64, size: 90),
      ];
      for (final card in cards.reversed) {
        doc.insert(3, BlockEmbed(diaryCardKey, card.encode()));
      }
      final reopened = Document.fromJson(
        jsonDecode(jsonEncode(doc.toDelta().toJson())) as List,
      );
      final delta = formattedNote(reopened.toDelta());
      expect(
        delta
            .toList()
            .where((o) => o.data is Map)
            .map(
              (o) => DiaryCardData.decode((o.data as Map)[diaryCardKey]).name,
            ),
        cards.map((c) => c.name),
      );
      var reads = 0;
      for (final pdf in [false, true]) {
        final bytes = await renderNoteExport(
          '日记',
          delta,
          pdf: pdf,
          readMedia: (c) async {
            expect(c.kind, 'image');
            reads++;
            return image;
          },
        );
        if (pdf) {
          final result = PdfDocument(inputBytes: bytes);
          expect(result.pages.count, 1);
          result.dispose();
        } else {
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          expect(frame.image.height, greaterThan(300));
          frame.image.dispose();
          codec.dispose();
        }
      }
      expect(reads, 2);
      reopened.close();
      doc.close();
    },
  );
}
