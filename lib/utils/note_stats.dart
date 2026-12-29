import '../models/note_item.dart';
import 'record_day.dart';

int todayNoteCharacterCount(
  Iterable<NoteItem> notes, {
  DateTime? now,
  int? boundary,
}) {
  final day = RecordDay.of(now ?? DateTime.now(), boundary: boundary);
  var total = 0;
  for (final note in notes) {
    if (note.archivedAt != null) continue;
    final createdDay = RecordDay.of(note.createdAt, boundary: boundary);
    if (createdDay.year == day.year &&
        createdDay.month == day.month &&
        createdDay.day == day.day) {
      total += note.plainTextPreview.replaceAll(RegExp(r'\s'), '').runes.length;
    }
  }
  return total;
}
