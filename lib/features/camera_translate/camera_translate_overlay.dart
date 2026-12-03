import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';

/// A recognised piece of text with its translation.
class TranslatedUnit {
  const TranslatedUnit({
    required this.unit,
    required this.language,
    required this.translation,
  });

  final TextUnit unit;

  /// Source language used for it (ML Kit code).
  final String language;

  /// Translated text, or the original when it wasn't translated.
  final String translation;

  /// Whether a box with the translation is drawn over the photo.
  bool get changed => _normalize(translation) != _normalize(unit.text);

  static String _normalize(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// One laid-out overlay box, in image pixels.
class OverlayItem {
  OverlayItem({
    required this.data,
    required this.box,
    required this.background,
    required this.foreground,
    required this.painter,
    required this.textOffset,
  });

  final TranslatedUnit data;

  /// The box that is painted (the text's quad, padded and possibly grown).
  final TextQuad box;
  final Color background;
  final Color foreground;

  /// Laid-out translation; null when nothing is drawn for this unit.
  final TextPainter? painter;

  /// Top-left of the text inside [box] (box-local, unrotated).
  final Offset textOffset;

  bool get drawn => painter != null;

  void dispose() => painter?.dispose();
}

/// Lays out every translation to fit its box: samples the box colour from
/// the photo, picks a contrasting text colour and shrinks the font until
/// the text fits (growing the box only when even the smallest size
/// doesn't). Yields to the UI between items so a long menu doesn't jank.
Future<List<OverlayItem>> layoutOverlay({
  required List<TranslatedUnit> units,
  required Uint8List? rgba,
  required int width,
  required int height,
  required TextDirection direction,
  bool Function()? cancelled,
}) async {
  final items = <OverlayItem>[];
  final minSize = minFontSizeFor(width, height);
  final imageSize = Size(width.toDouble(), height.toDouble());
  final sw = Stopwatch()..start();

  for (final u in units) {
    if (cancelled?.call() ?? false) break;
    if (sw.elapsedMilliseconds > 12) {
      await Future<void>.delayed(Duration.zero);
      sw.reset();
    }
    final quad = u.unit.quad;
    final lineH = quad.height / math.max(1, u.unit.lineCount);
    final bgArgb = rgba == null
        ? null
        : sampleBorderColor(rgba, width, height, quad, margin: math.max(2, lineH * 0.12));
    final bg = Color(bgArgb ?? 0xFFFFFFFF);
    final fg = Color(contrastingTextColor(bg.toARGB32()));

    final padX = (lineH * 0.18).clamp(1.5, 14.0);
    final padY = (lineH * 0.08).clamp(1.0, 8.0);
    var box = quad.inflate(padX, padY);

    if (!u.changed) {
      items.add(OverlayItem(
        data: u,
        box: box,
        background: bg,
        foreground: fg,
        painter: null,
        textOffset: Offset.zero,
      ));
      continue;
    }

    final innerW = math.max(4.0, quad.width + padX);
    final innerH = math.max(4.0, quad.height + padY);
    final maxSize = math.max(minSize, maxFontSizeFor(quad, u.unit.lineCount));
    final guess = estimateFontSize(Size(innerW, innerH), u.translation.runes.length);
    final hi = math.max(minSize, math.min(maxSize, guess * 1.6));

    final painter = TextPainter(
      textDirection: direction,
      textAlign: u.unit.lineCount == 1 ? TextAlign.center : TextAlign.start,
      textScaler: TextScaler.noScaling,
    );
    void layoutAt(double size) {
      painter.text = TextSpan(
        text: u.translation,
        style: TextStyle(
          color: fg,
          fontSize: size,
          height: 1.12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
        ),
      );
      painter.layout(minWidth: innerW, maxWidth: innerW);
    }

    final size = fitFontSize(
      minSize: minSize,
      maxSize: hi,
      fits: (s) {
        layoutAt(s);
        return painter.height <= innerH && painter.minIntrinsicWidth <= innerW + 0.5;
      },
    );
    layoutAt(size);

    if (painter.height > innerH) {
      // Even the smallest readable size overflows: grow the box downwards
      // (up to 4× the original) rather than make the text unreadable.
      final wanted = math.min(painter.height + padY * 2, quad.height * 4 + padY * 2);
      box = box.growTo(math.max(box.height, wanted), imageSize);
    }
    final textOffset = Offset(
      (box.width - innerW) / 2,
      math.max(0, (box.height - painter.height) / 2),
    );
    items.add(OverlayItem(
      data: u,
      box: box,
      background: bg,
      foreground: fg,
      painter: painter,
      textOffset: textOffset,
    ));
  }
  return items;
}

/// Draws the photo and (optionally) the translation boxes in image pixels.
/// Shared by the on-screen painter and the exported image.
void paintComposite(
  Canvas canvas,
  ui.Image image,
  List<OverlayItem> items, {
  bool showTranslation = true,
  int? selected,
  Color? highlight,
  double highlightWidth = 3,
}) {
  canvas.drawImage(image, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
  if (showTranslation) {
    final fill = Paint()..isAntiAlias = true;
    for (final item in items) {
      final painter = item.painter;
      if (painter == null) continue;
      final box = item.box;
      canvas.save();
      canvas.translate(box.center.dx, box.center.dy);
      if (box.isRotated) canvas.rotate(box.angle);
      final rect = Rect.fromCenter(center: Offset.zero, width: box.width, height: box.height);
      final radius = Radius.circular(math.min(box.height * 0.18, 10));
      canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), fill..color = item.background);
      canvas.clipRect(rect);
      painter.paint(canvas, rect.topLeft + item.textOffset);
      canvas.restore();
    }
  }
  if (selected != null && selected >= 0 && selected < items.length && highlight != null) {
    final c = items[selected].box.corners;
    final path = Path()
      ..moveTo(c[0].dx, c[0].dy)
      ..lineTo(c[1].dx, c[1].dy)
      ..lineTo(c[2].dx, c[2].dy)
      ..lineTo(c[3].dx, c[3].dy)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlightWidth
        ..strokeJoin = StrokeJoin.round
        ..color = highlight,
    );
  }
}

/// Renders the photo with translations at full working resolution as PNG.
Future<Uint8List> renderCompositePng(ui.Image image, List<OverlayItem> items) async {
  final recorder = ui.PictureRecorder();
  paintComposite(Canvas(recorder), image, items);
  final picture = recorder.endRecording();
  final out = await picture.toImage(image.width, image.height);
  picture.dispose();
  try {
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encode failed');
    return data.buffer.asUint8List();
  } finally {
    out.dispose();
  }
}

/// On-screen painter: the composite scaled to the widget, plus semantics
/// so TalkBack users can step through and open each piece of text.
class TranslatedPhotoPainter extends CustomPainter {
  TranslatedPhotoPainter({
    required this.image,
    required this.items,
    required this.showTranslation,
    required this.selected,
    required this.highlight,
    required this.onItemTap,
    required this.textDirection,
    required this.sourceDirection,
  });

  final ui.Image image;
  final List<OverlayItem> items;
  final bool showTranslation;
  final int? selected;
  final Color highlight;
  final ValueChanged<int> onItemTap;
  final TextDirection textDirection;
  final TextDirection sourceDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / image.width;
    canvas.save();
    canvas.scale(scale);
    paintComposite(
      canvas,
      image,
      items,
      showTranslation: showTranslation,
      selected: selected,
      highlight: highlight,
      highlightWidth: 2.5 / scale,
    );
    canvas.restore();
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) {
    final scale = size.width / image.width;
    return [
      for (var i = 0; i < items.length; i++)
        CustomPainterSemantics(
          key: ValueKey<int>(i),
          rect: Rect.fromLTRB(
            items[i].box.bounds.left * scale,
            items[i].box.bounds.top * scale,
            items[i].box.bounds.right * scale,
            items[i].box.bounds.bottom * scale,
          ),
          properties: SemanticsProperties(
            button: true,
            label: showTranslation ? items[i].data.translation : items[i].data.unit.text,
            textDirection: showTranslation && items[i].drawn ? textDirection : sourceDirection,
            onTap: () => onItemTap(i),
          ),
        ),
    ];
  };

  @override
  bool shouldRepaint(TranslatedPhotoPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.items != items ||
      oldDelegate.showTranslation != showTranslation ||
      oldDelegate.selected != selected ||
      oldDelegate.highlight != highlight;

  @override
  bool shouldRebuildSemantics(TranslatedPhotoPainter oldDelegate) =>
      oldDelegate.items != items || oldDelegate.showTranslation != showTranslation;
}
