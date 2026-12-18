import 'mood_face.dart';
import 'reading_image.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:mime/mime.dart';
import '../utils/note_media.dart';

class DiaryEmbedBuilder extends EmbedBuilder {
  const DiaryEmbedBuilder();
  @override
  String get key => diaryCardKey;
  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    try {
      final c = DiaryCardData.decode(embedContext.node.value.data as String);
      return _DiaryCard(key: ValueKey(c.encode()), card: c);
    } catch (_) {
      return const Text('附件格式无效');
    }
  }
}

class _DiaryCard extends StatefulWidget {
  const _DiaryCard({super.key, required this.card});
  final DiaryCardData card;
  @override
  State<_DiaryCard> createState() => _DiaryCardState();
}

class _DiaryCardState extends State<_DiaryCard> {
  late Future<Uint8List> data = NoteMedia.read(widget.card);
  AudioPlayer? player;
  @override
  void dispose() {
    player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.card, mood = c.kind == 'mood', audio = c.kind == 'audio';
    final fill = Color(
      mood
          ? moodColors[c.mood]
          : audio
          ? 0xffcce2df
          : 0xffdae0f6,
    );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 5),
      padding: c.kind == "image"
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.kind == "image"
            ? Colors.transparent
            : mood
            ? fill.withValues(alpha: .22)
            : fill,
        borderRadius: BorderRadius.circular(16),
      ),
      child: mood
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                MoodFace(c.mood, size: 38),
                const SizedBox(width: 12),
                Text(
                  moodLabels[c.mood],
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            )
          : FutureBuilder<Uint8List>(
              future: data,
              builder: (ctx, s) {
                if (s.hasError) {
                  return TextButton(
                    onPressed: () => setState(() => data = NoteMedia.read(c)),
                    child: const Text('附件未就绪 · 重试'),
                  );
                }
                if (!s.hasData) return const LinearProgressIndicator();
                if (!audio) {
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 760,
                        maxHeight: 520,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: GestureDetector(
                          onTap: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            Navigator.push<void>(
                              ctx,
                              MaterialPageRoute(
                                builder: (_) =>
                                    ReadingImage(s.data!, name: c.name),
                              ),
                            );
                          },
                          child: Stack(
                            alignment: Alignment.bottomRight,
                            children: [
                              Image.memory(
                                s.data!,
                                semanticLabel: '点击放大：${c.name}',
                                cacheWidth: 1280,
                                fit: BoxFit.contain,
                                errorBuilder: (_, _, _) => const Text('图片解码失败'),
                              ),
                              const Padding(
                                padding: EdgeInsets.all(8),
                                child: CircleAvatar(
                                  radius: 15,
                                  backgroundColor: Colors.black54,
                                  child: Icon(
                                    Icons.open_in_full,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }
                final p = player ??= AudioPlayer();
                return Row(
                  children: [
                    const Icon(Icons.graphic_eq, color: Colors.black87),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        c.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.black87),
                      ),
                    ),
                    StreamBuilder<PlayerState>(
                      stream: p.onPlayerStateChanged,
                      builder: (ctx, state) => IconButton(
                        tooltip: state.data == PlayerState.playing
                            ? '暂停'
                            : '播放',
                        icon: Icon(
                          state.data == PlayerState.playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          color: Colors.black87,
                        ),
                        onPressed: () async {
                          try {
                            if (p.state == PlayerState.playing) {
                              await p.pause();
                            } else if (p.state == PlayerState.paused) {
                              await p.resume();
                            } else {
                              await p.play(
                                BytesSource(
                                  s.data!,
                                  mimeType: lookupMimeType(c.name),
                                ),
                              );
                            }
                          } catch (e) {
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(content: Text('播放失败：$e')),
                              );
                            }
                          }
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}
