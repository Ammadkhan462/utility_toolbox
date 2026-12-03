import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';
import 'package:utility_toolbox/features/id_card_scan/services/id_card_pdf.dart';

/// Output resolution of the stacked JPG and the caption bitmaps:
/// 12 px/mm ≈ 305 dpi, a crisp print at real card size.
const double kIdCardPxPerMm = 12;

const _captionColor = Color(0xFF5F6368);

TextPainter _caption(String text, TextDirection direction, double heightPx) => TextPainter(
  text: TextSpan(
    text: text,
    style: TextStyle(fontSize: heightPx * 0.55, fontWeight: FontWeight.w700, color: _captionColor, letterSpacing: 0.4),
  ),
  textDirection: direction,
  maxLines: 1,
)..layout();

/// Renders a caption ("Front", "पीछे", "اگلا رخ" …) to an RGBA bitmap. Flutter
/// shapes every script, so the PDF needs no fonts for it.
Future<IdCardLabelBitmap> renderIdCardLabel(String text, TextDirection direction) async {
  final heightPx = (kIdCardLabelMm * kIdCardPxPerMm).round();
  final painter = _caption(text, direction, heightPx.toDouble());
  final width = (painter.width + 8).ceil().clamp(8, 4000);
  final recorder = ui.PictureRecorder();
  painter.paint(ui.Canvas(recorder), Offset(4, (heightPx - painter.height) / 2));
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, heightPx);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return IdCardLabelBitmap(rgba: data!.buffer.asUint8List(), width: width, height: heightPx);
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _decode(String path, int targetWidth) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final codec = await descriptor.instantiateCodec(targetWidth: targetWidth.clamp(1, descriptor.width));
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

/// Both sides stacked on one white image at real size (≈305 dpi), with
/// rounded card corners and optional captions. Returns JPEG bytes.
Future<Uint8List> composeIdCardJpg({
  required List<IdCardImage> sides,
  required List<String>? labels,
  required TextDirection direction,
  int quality = 92,
}) async {
  final sheet = stackedCardsSheet(
    portrait: [for (final s in sides) isPortraitImage(s.width, s.height)],
    labels: labels != null,
    labelHeightMm: kIdCardLabelMm,
  );
  const s = kIdCardPxPerMm;
  final width = (sheet.paper.width * s).round();
  final height = (sheet.paper.height * s).round();

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint()..color = const Color(0xFFFFFFFF));
  const radius = Radius.circular(kIdCardCornerMm * s);

  for (final (i, side) in sides.indexed) {
    final place = sheet.cards[i];
    final fitted = fitImageInCard(place.card, side.width / side.height);
    final dst = Rect.fromLTWH(fitted.left * s, fitted.top * s, fitted.width * s, fitted.height * s);
    final image = await _decode(side.path, dst.width.round());
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(dst, radius));
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.high,
    );
    canvas.restore();
    image.dispose();

    final frame = place.card;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(frame.left * s, frame.top * s, frame.width * s, frame.height * s), radius),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFFBDBDBD),
    );

    final label = place.label;
    if (labels != null && label != null && i < labels.length) {
      final painter = _caption(labels[i], direction, label.height * s);
      painter.paint(
        canvas,
        Offset(frame.centerX * s - painter.width / 2, label.top * s + (label.height * s - painter.height) / 2),
      );
      painter.dispose();
    }
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    // PNG encoding runs on the engine's IO thread; the JPEG step is native.
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return await FlutterImageCompress.compressWithList(
      png!.buffer.asUint8List(),
      minWidth: width,
      minHeight: height,
      quality: quality,
      format: CompressFormat.jpeg,
    );
  } finally {
    image.dispose();
  }
}
