import 'dart:typed_data';
import 'package:flutter/material.dart';

class ReadingImage extends StatefulWidget {
  const ReadingImage(this.bytes, {super.key, required this.name});
  final Uint8List bytes;
  final String name;
  @override
  State<ReadingImage> createState() => _ReadingImageState();
}

class _ReadingImageState extends State<ReadingImage> {
  final transform = TransformationController();
  Offset point = Offset.zero;
  bool chrome = true;
  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onTap: () => setState(() => chrome = !chrome),
          onDoubleTapDown: (d) => point = d.localPosition,
          onDoubleTap: () {
            transform.value = transform.value.getMaxScaleOnAxis() > 1.01
                ? Matrix4.identity()
                : (Matrix4.identity()
                    ..setEntry(0, 0, 2.5)
                    ..setEntry(1, 1, 2.5)
                    ..setEntry(0, 3, -1.5 * point.dx)
                    ..setEntry(1, 3, -1.5 * point.dy));
          },
          child: InteractiveViewer(
            transformationController: transform,
            maxScale: 8,
            child: Image.memory(
              widget.bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const Center(
                child: Text('图片解码失败', style: TextStyle(color: Colors.white)),
              ),
            ),
          ),
        ),
        if (chrome)
          Align(
            alignment: Alignment.topCenter,
            child: SafeArea(
              child: Material(
                color: Colors.black54,
                child: Row(
                  children: [
                    const CloseButton(color: Colors.white),
                    Expanded(
                      child: Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    IconButton(
                      tooltip: '还原大小',
                      onPressed: () => transform.value = Matrix4.identity(),
                      icon: const Icon(Icons.fit_screen, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
