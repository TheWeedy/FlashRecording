import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'note_media.dart';

// One undo operation for the whole selection, one block per photo.
void insertPhotos(QuillController controller, List<DiaryCardData> photos) =>
    insertDiaryCards(controller, photos);

void insertDiaryCards(QuillController controller, List<DiaryCardData> photos) {
  if (photos.isEmpty) return;
  final doc = controller.document,
      sel = controller.selection,
      max = doc.length - 1;
  final at = sel.isValid ? sel.start.clamp(0, max) : max;
  final end = sel.isValid ? sel.end.clamp(at, max) : at;
  final change = Delta()..retain(at);
  var offset = at;
  if (at > 0 && doc.getPlainText(at - 1, 1) != '\n') {
    change.insert('\n');
    offset++;
  }
  for (final photo in photos) {
    change
      ..insert({diaryCardKey: photo.encode()})
      ..insert('\n');
    offset += 2;
  }
  change.delete(end - at);
  doc.history.lastRecorded = 0;
  final next = TextSelection.collapsed(offset: offset);
  controller.compose(change, next, ChangeSource.local);
  controller.updateSelection(next, ChangeSource.local);
  doc.history.lastRecorded = 0;
}
