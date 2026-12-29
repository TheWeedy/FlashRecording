import 'package:flutter_test/flutter_test.dart';
import 'package:recordmytime/models/note_item.dart';
import 'package:recordmytime/utils/note_stats.dart';

NoteItem note(String id, String text, DateTime created, {DateTime? archived}) {
  return NoteItem(
    id: id,
    title: id,
    deltaJson: '[]',
    plainTextPreview: text,
    createdAt: created,
    updatedAt: created,
    archivedAt: archived,
  );
}

void main() {
  test(
    'daily note character count counts non-whitespace characters of today',
    () {
      final now = DateTime(2026, 12, 28, 20, 0);
      final notes = [
        note('a', '今天写了十个字加一行', DateTime(2026, 12, 28, 9, 0)),
        note('b', 'abc', DateTime(2026, 12, 28, 15, 0)),
        note('old', '昨天的笔记不计入', DateTime(2026, 12, 27, 18, 0)),
        note('arch', '归档不计', DateTime(2026, 12, 28, 10, 0), archived: now),
      ];
      expect(todayNoteCharacterCount(notes, now: now), 10 + 3);
      expect(
        todayNoteCharacterCount(notes, now: DateTime(2026, 12, 29, 9, 0)),
        0,
      );
    },
  );

  test('daily count respects late rollover boundary', () {
    final notes = [
      note('morning', '清晨四字', DateTime(2026, 12, 29, 4, 30)),
    ];
    final now = DateTime(2026, 12, 29, 3, 30);
    expect(todayNoteCharacterCount(notes, now: now, boundary: 0), 4);
    expect(todayNoteCharacterCount(notes, now: now, boundary: 4), 0);
  });
}
