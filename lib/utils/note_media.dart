import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:sqflite/sqflite.dart';
import 'app_maintenance.dart';
import 'local_database.dart';

const diaryCardKey = 'diaryCard';
const moodLabels = ['开心', '平静', '烦躁', '期待', '疲惫', '低落'];
const moodFaces = ['😊', '😌', '😠', '🤩', '😥', '😔'];
const moodColors = [
  0xffffdf89,
  0xffc5d5ac,
  0xffedb1a1,
  0xffadc7ed,
  0xffe7d8cc,
  0xffc5bee8,
];
const _chunk = 192 * 1024;
const mediaLimit = 8 * 1024 * 1024;

class DiaryCardData {
  const DiaryCardData(
    this.kind,
    this.name, {
    this.hash = '',
    this.size = 0,
    this.mood = 0,
  });
  final String kind, name, hash;
  final int size, mood;
  int get chunks => (size + _chunk - 1) ~/ _chunk;
  String encode() => jsonEncode({
    'kind': kind,
    'name': name,
    'hash': hash,
    'size': size,
    'mood': mood,
  });
  factory DiaryCardData.decode(String raw) {
    final m = jsonDecode(raw) as Map;
    final data = DiaryCardData(
      m['kind'] as String,
      m['name'] as String,
      hash: m['hash'] as String,
      size: m['size'] as int,
      mood: m['mood'] as int,
    );
    if (!['image', 'audio', 'mood'].contains(data.kind) ||
        data.mood < 0 ||
        data.mood >= moodFaces.length ||
        data.kind != 'mood' &&
            (!RegExp(r'^[a-f0-9]{64}$').hasMatch(data.hash) ||
                data.size <= 0 ||
                data.size > mediaLimit)) {
      throw const FormatException('附件描述无效');
    }
    return data;
  }
}

class NoteMedia {
  static const entity = 'diary_media_chunk';
  static Future<DiaryCardData> store(
    String kind,
    String name,
    Uint8List bytes,
  ) {
    return AppMaintenance.guardWrite(() async {
      if (bytes.isEmpty || bytes.length > mediaLimit) {
        throw const FormatException('附件大小应在 1 字节至 8 MB 之间');
      }
      final card = DiaryCardData(
        kind,
        name,
        hash: sha256.convert(bytes).toString(),
        size: bytes.length,
      );
      final db = await LocalDatabase.instance.database;
      await db.transaction((txn) async {
        for (int i = 0; i < card.chunks; i++) {
          await txn.insert('note_media_chunks', {
            'id': '${card.hash}-$i',
            'bytes': Uint8List.sublistView(
              bytes,
              i * _chunk,
              math.min(bytes.length, (i + 1) * _chunk),
            ),
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      });
      return card;
    });
  }

  static Future<Uint8List> read(DiaryCardData card) async =>
      _read(await LocalDatabase.instance.database, card);

  static Future<Uint8List> _read(
    DatabaseExecutor db,
    DiaryCardData card,
  ) async {
    final bytes = BytesBuilder(copy: false);
    for (int i = 0; i < card.chunks; i++) {
      final r = await db.query(
        'note_media_chunks',
        where: 'id=?',
        whereArgs: ['${card.hash}-$i'],
      );
      if (r.isEmpty) throw const FormatException('附件尚未同步，请刷新后重试');
      bytes.add(r.first['bytes'] as Uint8List);
    }
    final result = bytes.takeBytes();
    if (result.length != card.size ||
        sha256.convert(result).toString() != card.hash) {
      throw const FormatException('附件校验失败');
    }
    return result;
  }

  static Future<Iterable<DiaryCardData>> _references(
    DatabaseExecutor db,
  ) async {
    final cards = <String, DiaryCardData>{};
    final rows = await db.query(
      'notes',
      columns: ['delta_json'],
      where: 'delta_json LIKE ?',
      whereArgs: ['%"$diaryCardKey"%'],
    );
    for (final row in rows) {
      for (final op in jsonDecode(row['delta_json'] as String) as List) {
        final v = op['insert'];
        if (v is Map && v[diaryCardKey] is String) {
          final c = DiaryCardData.decode(v[diaryCardKey]);
          if (c.kind == 'mood') continue;
          if (cards[c.hash]?.size != null && cards[c.hash]!.size != c.size) {
            throw const FormatException('附件大小不一致');
          }
          cards[c.hash] = c;
        }
      }
    }
    return cards.values;
  }

  // Always validate against the supplied snapshot, never the active database.
  static Future<void> validateAll(DatabaseExecutor db) async {
    for (final card in await _references(db)) {
      await _read(db, card);
    }
  }

  static Future<void> sync(PocketBase pb, String owner) {
    return AppMaintenance.guardWrite(() async {
      final db = await LocalDatabase.instance.database;
      final cards = await _references(db);
      if (cards.isEmpty) return;
      final collection = pb.collection('sync_records');
      final remote = await collection.getFullList(
        filter: 'owner="$owner" && entity_type="$entity"',
        fields: 'id,local_id',
      );
      final ids = {for (final r in remote) r.getStringValue('local_id'): r.id};
      final locals = (await db.query(
        'note_media_chunks',
        columns: ['id'],
      )).map((r) => r['id']).toSet();
      for (final c in cards) {
        for (int i = 0; i < c.chunks; i++) {
          final id = '${c.hash}-$i', rid = ids[id];
          if (locals.contains(id) && rid != null) continue;
          if (rid == null && locals.contains(id)) {
            final r = await db.query(
              'note_media_chunks',
              where: 'id=?',
              whereArgs: [id],
            );
            await collection.create(
              body: {
                'owner': owner,
                'entity_type': entity,
                'local_id': id,
                'updated_at': DateTime.now().toUtc().toIso8601String(),
                'payload_json': jsonEncode({
                  'bytes': base64Encode(r.first['bytes'] as Uint8List),
                }),
              },
            );
          } else if (rid != null) {
            final row = await collection.getOne(rid, fields: 'payload_json');
            final bytes = base64Decode(
              jsonDecode(row.getStringValue('payload_json'))['bytes'] as String,
            );
            if (bytes.length != math.min(_chunk, c.size - i * _chunk)) {
              throw const FormatException('附件分片大小错误');
            }
            await db.insert('note_media_chunks', {
              'id': id,
              'bytes': bytes,
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          } else {
            throw const FormatException('附件未完整上传，请在原设备同步');
          }
        }
      }
    });
  }
}
