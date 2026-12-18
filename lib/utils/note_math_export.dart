import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'note_markup.dart';

// Lay out TeX off screen so exports don't depend on the visible scroll region,
// app brightness or device font scaling. Cache repeated symbols per export.
class NoteMathExport {
  final _images = <(String, double, bool), ui.Image?>{};
  final _placements = <TextPainter, List<(ui.Image, Size)>>{};

  InlineSpan span(String source, TextStyle style, {bool block = false}) {
    final size = style.fontSize! * (block ? 1.16 : 1);
    final image = _images.putIfAbsent((
      source,
      size,
      block,
    ), () => _render(source, size, block));
    if (image == null) {
      return TextSpan(
        text: source,
        style: style.copyWith(fontFamily: 'monospace'),
      );
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: RawImage(image: image),
    );
  }

  void layout(
    TextPainter painter,
    List<InlineSpan> runs,
    double width, {
    double minWidth = 0,
  }) {
    final images = <(ui.Image, Size)>[];
    for (final run in runs.whereType<WidgetSpan>()) {
      final image = (run.child as RawImage).image!;
      final scale = math.min(1.0, (width - 4) / image.width);
      images.add((
        image,
        Size(image.width * scale + 4, image.height * scale + 4),
      ));
    }
    if (images.isNotEmpty) {
      _placements[painter] = images;
      painter.setPlaceholderDimensions([
        for (final (_, size) in images)
          PlaceholderDimensions(
            size: size,
            alignment: PlaceholderAlignment.middle,
          ),
      ]);
    }
    painter.layout(minWidth: minWidth, maxWidth: width);
  }

  void paint(TextPainter painter, Canvas canvas, Offset origin) {
    painter.paint(canvas, origin);
    final images = _placements[painter];
    if (images == null) return;
    final boxes = painter.inlinePlaceholderBoxes!;
    for (var i = 0; i < boxes.length; i++) {
      final img = images[i].$1;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        boxes[i].toRect().shift(origin).deflate(2),
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
  }

  ui.Image? _render(String source, double size, bool block) {
    final boundary = RenderRepaintBoundary();
    final pipeline = PipelineOwner();
    final focus = FocusManager();
    final owner = BuildOwner(focusManager: focus);
    const bounds = BoxConstraints.tightFor(width: 4096, height: 1200);
    final view = RenderView(
      view: WidgetsBinding.instance.platformDispatcher.views.first,
      configuration: const ViewConfiguration(
        logicalConstraints: bounds,
        physicalConstraints: bounds,
      ),
      child: RenderPositionedBox(alignment: Alignment.topLeft, child: boundary),
    );
    pipeline.rootNode = view;
    view.prepareInitialFrame();
    bool invalid = false;
    final root = RenderObjectToWidgetAdapter<RenderBox>(
      container: boundary,
      child: MediaQuery(
        data: const MediaQueryData(),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Math.tex(
              mathBody(source),
              mathStyle: block ? MathStyle.display : MathStyle.text,
              textStyle: TextStyle(
                fontSize: size,
                color: const Color(0xff18212b),
              ),
              onErrorFallback: (_) {
                invalid = true;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    ).attachToRenderTree(owner);
    try {
      owner.buildScope(root);
      owner.finalizeTree();
      pipeline.flushLayout();
      pipeline.flushCompositingBits();
      pipeline.flushPaint();
      if (invalid || boundary.size.isEmpty) return null;
      return boundary.toImageSync();
    } finally {
      RenderObjectToWidgetAdapter<RenderBox>(
        container: boundary,
      ).attachToRenderTree(owner, root);
      owner.buildScope(root);
      owner.finalizeTree();
      pipeline.rootNode = null;
      view.child?.dispose();
      view.dispose();
      boundary.dispose();
      pipeline.dispose();
      focus.dispose();
    }
  }

  void dispose() {
    for (final image in _images.values) {
      image?.dispose();
    }
  }
}
