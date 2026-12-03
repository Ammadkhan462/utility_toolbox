/// Isolate entry points that make the final files: the exact-size photo
/// (JPEG, 300 DPI) and the print sheet (JPEG and PDF at real size). No
/// Flutter imports; run with `compute()`.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';

class RenderJob {
  const RenderJob({
    required this.sourcePath,
    required this.sourceW,
    required this.sourceH,
    required this.map,
    required this.outW,
    required this.outH,
    this.alpha,
    this.bgArgb,
    this.brightness = 0,
    this.contrast = 1,
  });

  /// Prepared (EXIF-baked, size-capped) JPEG.
  final String sourcePath;
  final int sourceW, sourceH;

  /// Output pixel → source pixel.
  final Affine2D map;
  final int outW, outH;

  /// Subject mask (sourceW × sourceH); used only when [bgArgb] is set.
  final Uint8List? alpha;

  /// New background colour; null keeps the original photo.
  final int? bgArgb;
  final double brightness, contrast;
}

/// Renders the exact-size photo and returns JPEG bytes with 300 DPI set.
Future<Uint8List> renderPhotoInIsolate(RenderJob job) async {
  final decoded = img.decodeJpg(await File(job.sourcePath).readAsBytes());
  if (decoded == null || decoded.width != job.sourceW || decoded.height != job.sourceH) {
    throw StateError('prepared image changed');
  }
  final replace = job.bgArgb != null && job.alpha != null;
  final out = renderPhoto(
    decoded,
    job.map,
    job.outW,
    job.outH,
    alpha: replace ? job.alpha : null,
    bgArgb: job.bgArgb ?? 0xFFFFFFFF,
    brightness: job.brightness,
    contrast: job.contrast,
  );
  return withJpegDpi(img.encodeJpg(out, quality: 95), exportDpi);
}

/// Resamples [src] through [map] into an [outW]×[outH] RGB image.
///
/// With an [alpha] mask the subject is composited over [bgArgb] and the tone
/// adjustment touches the subject only (the background stays pure). Without
/// one the whole photo is adjusted. Anything outside the source is filled
/// with [bgArgb].
img.Image renderPhoto(
  img.Image src,
  Affine2D map,
  int outW,
  int outH, {
  Uint8List? alpha,
  int bgArgb = 0xFFFFFFFF,
  double brightness = 0,
  double contrast = 1,
}) {
  var source = src.numChannels == 3 ? src : src.convert(numChannels: 3);
  var mask = alpha;
  var m = map;

  // Big shrink: box-downscale first so bilinear sampling doesn't alias.
  final footprint = m.footprint;
  if (footprint > 1.5) {
    final nw = math.max(1, (source.width / footprint).round());
    final nh = math.max(1, (source.height / footprint).round());
    final sx = nw / source.width, sy = nh / source.height;
    if (mask != null) {
      final mImg = img.Image.fromBytes(
        width: source.width,
        height: source.height,
        bytes: mask.buffer,
        bytesOffset: mask.offsetInBytes,
        numChannels: 1,
      );
      final small = img.copyResize(mImg, width: nw, height: nh, interpolation: img.Interpolation.average);
      mask = Uint8List.fromList(small.getBytes(order: img.ChannelOrder.red));
    }
    source = img.copyResize(source, width: nw, height: nh, interpolation: img.Interpolation.average);
    m = m.scaledSource(sx, sy);
  }

  final sw = source.width, sh = source.height;
  final rgb = source.getBytes(order: img.ChannelOrder.rgb);
  final lut = toneLut(brightness, contrast);
  final neutral = isNeutralTone(brightness, contrast);
  final br = (bgArgb >> 16) & 0xFF, bgG = (bgArgb >> 8) & 0xFF, bb = bgArgb & 0xFF;
  final out = Uint8List(outW * outH * 3);

  var o = 0;
  for (var oy = 0; oy < outH; oy++) {
    for (var ox = 0; ox < outW; ox++, o += 3) {
      // Pixel centres on both sides.
      final p = m.apply(ox + 0.5, oy + 0.5);
      final fx = p.x - 0.5, fy = p.y - 0.5;
      final x0 = fx.floor(), y0 = fy.floor();
      final tx = fx - x0, ty = fy - y0;
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (var k = 0; k < 4; k++) {
        final xi = x0 + (k & 1), yi = y0 + (k >> 1);
        if (xi < 0 || yi < 0 || xi >= sw || yi >= sh) continue;
        final w = ((k & 1) == 1 ? tx : 1 - tx) * ((k >> 1) == 1 ? ty : 1 - ty);
        if (w == 0) continue;
        final idx = yi * sw + xi;
        final wa = w * (mask == null ? 1.0 : mask[idx] / 255);
        if (wa == 0) continue;
        final j = idx * 3;
        r += wa * (neutral ? rgb[j] : lut[rgb[j]]);
        g += wa * (neutral ? rgb[j + 1] : lut[rgb[j + 1]]);
        b += wa * (neutral ? rgb[j + 2] : lut[rgb[j + 2]]);
        a += wa;
      }
      final ia = 1 - a;
      out[o] = (r + br * ia).round().clamp(0, 255);
      out[o + 1] = (g + bgG * ia).round().clamp(0, 255);
      out[o + 2] = (b + bb * ia).round().clamp(0, 255);
    }
  }
  return img.Image.fromBytes(width: outW, height: outH, bytes: out.buffer, numChannels: 3, order: img.ChannelOrder.rgb);
}

// ── Print sheet ───────────────────────────────────────────────────────────

class SheetJob {
  const SheetJob(this.photoJpeg, this.layout);

  final Uint8List photoJpeg;
  final SheetLayout layout;
}

/// Light grey, thin enough to vanish under scissors.
const _cutLineArgb = 0xFFBDBDBD;

/// Sheet as a 300 DPI JPEG at real size.
Future<Uint8List> renderSheetJpgInIsolate(SheetJob job) async {
  final photo = img.decodeJpg(job.photoJpeg);
  if (photo == null) throw const FormatException('photo');
  final l = job.layout;
  final sheet = img.Image(width: mmToPx(l.sheetWidthMm), height: mmToPx(l.sheetHeightMm));
  img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
  final pw0 = mmToPx(l.photoWidthMm), ph0 = mmToPx(l.photoHeightMm);
  final tile = photo.width == pw0 && photo.height == ph0
      ? photo
      : img.copyResize(photo, width: pw0, height: ph0, interpolation: img.Interpolation.cubic);
  final line = img.ColorRgb8((_cutLineArgb >> 16) & 0xFF, (_cutLineArgb >> 8) & 0xFF, _cutLineArgb & 0xFF);
  for (final c in l.cells) {
    final x = (c.x / mmPerInch * exportDpi).round(), y = (c.y / mmPerInch * exportDpi).round();
    img.drawRect(sheet, x1: x - 1, y1: y - 1, x2: x + pw0, y2: y + ph0, color: line);
    img.compositeImage(sheet, tile, dstX: x, dstY: y);
  }
  return withJpegDpi(img.encodeJpg(sheet, quality: 93), exportDpi);
}

/// Sheet as a PDF page of the exact paper size, photos at exact mm size.
Future<Uint8List> renderSheetPdfInIsolate(SheetJob job) async {
  final l = job.layout;
  final doc = pw.Document(title: 'Passport photos', creator: 'Toolbox');
  final image = pw.MemoryImage(job.photoJpeg);
  const mm = PdfPageFormat.mm;
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat(l.sheetWidthMm * mm, l.sheetHeightMm * mm, marginAll: 0),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Stack(
        fit: pw.StackFit.expand,
        children: [
          for (final c in l.cells) ...[
            pw.Positioned(
              left: c.x * mm - 0.3,
              top: c.y * mm - 0.3,
              child: pw.Container(
                width: l.photoWidthMm * mm + 0.6,
                height: l.photoHeightMm * mm + 0.6,
                decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColor.fromInt(_cutLineArgb), width: 0.3)),
              ),
            ),
            pw.Positioned(
              left: c.x * mm,
              top: c.y * mm,
              child: pw.Image(image, width: l.photoWidthMm * mm, height: l.photoHeightMm * mm, fit: pw.BoxFit.fill),
            ),
          ],
        ],
      ),
    ),
  );
  return doc.save();
}
