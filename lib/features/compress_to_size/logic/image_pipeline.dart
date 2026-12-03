/// Pure-Dart image and PDF work for "Compress to Exact Size", written as
/// top-level functions over plain data so it can run in `Isolate.run`.
///
/// Used for: PNG/WebP/GIF inputs (transparency → white), exact pixel
/// dimensions, the fallback when the native encoder is unavailable, and
/// building the rasterised PDF.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_search.dart';

/// Thrown when the bytes can't be decoded as an image.
class UndecodableImage implements Exception {
  const UndecodableImage();
}

/// Biggest image (in pixels) we decode fully in Dart. A 25 MP RGBA bitmap
/// is ~100 MB; bigger files go through the native, subsampled decoder.
const maxDartDecodePixels = 25 * 1000 * 1000;

/// Pixel size from the header only, or null when unknown.
({int width, int height})? peekImageSize(Uint8List bytes) {
  try {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) return null;
    return (width: info.width, height: info.height);
  } catch (_) {
    return null;
  }
}

/// Decodes [bytes] and makes it ready for JPEG: EXIF rotation applied to
/// the pixels, transparency flattened onto white, long side capped at
/// [maxLongSide].
img.Image decodeForJpeg(Uint8List bytes, {int maxLongSide = maxWorkingLongSide}) =>
    readyForJpeg(_decode(bytes), maxLongSide: maxLongSide);

img.Image _decode(Uint8List bytes) {
  final img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes, frame: 0);
  } catch (_) {
    throw const UndecodableImage();
  }
  if (decoded == null || decoded.width == 0 || decoded.height == 0) {
    throw const UndecodableImage();
  }
  return decoded;
}

/// See [decodeForJpeg].
img.Image readyForJpeg(img.Image decoded, {int maxLongSide = maxWorkingLongSide}) {
  final ifd = decoded.exif.imageIfd;
  var out = (ifd.hasOrientation && ifd.orientation != 1) ? img.bakeOrientation(decoded) : decoded;
  out = flattenOnWhite(out);
  final capped = capLongSide(out.width, out.height, max: maxLongSide);
  if (capped.width != out.width) {
    out = img.copyResize(out, width: capped.width, height: capped.height, interpolation: img.Interpolation.average);
  }
  return out;
}

/// JPEG has no alpha: draw transparent images onto white (not black).
img.Image flattenOnWhite(img.Image src) {
  if (!src.hasAlpha) return src;
  final flat = img.Image(width: src.width, height: src.height)..clear(img.ColorRgb8(255, 255, 255));
  return img.compositeImage(flat, src);
}

/// Whether the decoded image actually uses transparency (any pixel not
/// fully opaque). Sampled on a grid so big images stay fast.
bool usesTransparency(img.Image src) {
  if (!src.hasAlpha) return false;
  final stepX = (src.width / 256).ceil().clamp(1, src.width);
  final stepY = (src.height / 256).ceil().clamp(1, src.height);
  for (var y = 0; y < src.height; y += stepY) {
    for (var x = 0; x < src.width; x += stepX) {
      if (src.getPixel(x, y).a < src.maxChannelValue) return true;
    }
  }
  return false;
}

/// Exactly [width]×[height] from [src] using [mode] (see [planFit]).
img.Image fitExact(img.Image src, int width, int height, FitMode mode) {
  final plan = planFit(src.width, src.height, width, height, mode);
  if (mode == FitMode.crop) {
    final cropped = (plan.cropW == src.width && plan.cropH == src.height)
        ? src
        : img.copyCrop(src, x: plan.cropX, y: plan.cropY, width: plan.cropW, height: plan.cropH);
    if (cropped.width == width && cropped.height == height) return cropped;
    return _resize(cropped, width, height);
  }
  final drawn = (plan.drawW == src.width && plan.drawH == src.height) ? src : _resize(src, plan.drawW, plan.drawH);
  if (plan.drawW == width && plan.drawH == height) return drawn;
  final frame = img.Image(width: width, height: height)..clear(img.ColorRgb8(255, 255, 255));
  return img.compositeImage(frame, drawn, dstX: plan.dx, dstY: plan.dy);
}

img.Image _resize(img.Image src, int w, int h) => img.copyResize(
  src,
  width: w,
  height: h,
  // Area averaging when shrinking (sharp, no aliasing); cubic when the
  // user asked for a bigger exact size than the photo has.
  interpolation: (w < src.width && h < src.height) ? img.Interpolation.average : img.Interpolation.cubic,
);

Uint8List encodeJpeg(img.Image image, int quality) =>
    img.encodeJpg(image, quality: quality.clamp(1, 100), chroma: img.JpegChroma.yuv420);

/// JPEG bytes plus the pixel size they hold.
class EncodedImage {
  const EncodedImage(this.bytes, this.width, this.height);

  final Uint8List bytes;
  final int width;
  final int height;
}

/// Input for [compressImageInDart].
class DartImageJob {
  const DartImageJob({
    required this.source,
    required this.targetBytes,
    this.exactWidth,
    this.exactHeight,
    this.fit = FitMode.crop,
    this.minShortSide = 100,
    this.minBytes,
    this.cleanSignature = false,
  });

  /// Encoded image (any format the `image` package reads).
  final Uint8List source;
  final int targetBytes;
  final int? exactWidth;
  final int? exactHeight;
  final FitMode fit;
  final int minShortSide;

  /// Lower limit of the form's accepted range, if any.
  final int? minBytes;

  /// Run [cleanSignatureImage] first.
  final bool cleanSignature;

  bool get hasExact => exactWidth != null && exactHeight != null;
}

/// What a compression produced. When [fits] is false, [image] is the
/// smallest file we could make (the honest minimum).
class ImageOutcome {
  const ImageOutcome({required this.image, required this.quality, required this.fits});

  final EncodedImage image;
  final int quality;
  final bool fits;
}

/// Full pure-Dart pipeline: decode → (exact size) → size search. Exact
/// dimensions are never changed, so only the quality is searched then.
Future<ImageOutcome> compressImageInDart(DartImageJob job) async {
  var base = decodeForJpeg(job.source);
  if (job.cleanSignature) base = cleanSignatureImage(base);
  if (job.hasExact) {
    base = fitExact(base, job.exactWidth!, job.exactHeight!, job.fit);
  }
  return searchImage(
    base,
    job.targetBytes,
    allowDownscale: !job.hasExact,
    minShortSide: job.minShortSide,
    minBytes: job.minBytes,
  );
}

/// Size search over a decoded image with the Dart JPEG encoder.
Future<ImageOutcome> searchImage(
  img.Image base,
  int targetBytes, {
  bool allowDownscale = true,
  int minShortSide = 100,
  int? minBytes,
  CancelToken? cancel,
}) async {
  final short = base.width < base.height ? base.width : base.height;
  final resized = <String, img.Image>{};
  img.Image at(double scale) {
    final s = scaledSize(base.width, base.height, scale);
    if (s.width == base.width && s.height == base.height) return base;
    return resized.putIfAbsent(
      '${s.width}x${s.height}',
      () => img.copyResize(base, width: s.width, height: s.height, interpolation: img.Interpolation.average),
    );
  }

  final result = await searchToTarget<EncodedImage>(
    SearchSpec(
      targetBytes: targetBytes,
      allowDownscale: allowDownscale,
      minScale: minScaleFor(short, minShortSide: minShortSide),
    ),
    (scale, q) async {
      final image = at(scale);
      final bytes = encodeJpeg(image, q);
      return SearchAttempt(
        scale: scale,
        quality: q,
        size: bytes.length,
        payload: EncodedImage(bytes, image.width, image.height),
      );
    },
    cancel: cancel,
  );
  var best = result.best;
  // Already below the form's minimum at the best quality (tiny, smooth
  // images): spend more bytes on colour detail to get back into range.
  if (minBytes != null && result.fits && best.size < minBytes) {
    final image = at(best.scale);
    for (final q in const [97, 100]) {
      final bytes = img.encodeJpg(image, quality: q, chroma: img.JpegChroma.yuv444);
      if (bytes.length > targetBytes) break;
      best = SearchAttempt(
        scale: best.scale,
        quality: q,
        size: bytes.length,
        payload: EncodedImage(bytes, image.width, image.height),
      );
      if (bytes.length >= minBytes) break;
    }
  }
  return ImageOutcome(image: best.payload, quality: best.quality, fits: result.fits);
}

/// Makes a photographed signature look scanned: the paper becomes pure
/// white and the ink darker, keeping the ink's colour (blue stays blue).
///
/// Levels are taken from the luminance histogram: the median is the paper
/// (ink covers a small share of a signature photo), the darkest 1% is the
/// ink. Returns [src] unchanged when there is no clear contrast to work
/// with.
img.Image cleanSignatureImage(img.Image input) {
  final src = (input.format == img.Format.uint8 && input.numChannels >= 3 && !input.hasPalette)
      ? input
      : input.convert(format: img.Format.uint8, numChannels: 3);
  final hist = List<int>.filled(256, 0);
  final n = src.width * src.height;
  if (n == 0) return src;
  int lum(num r, num g, num b) => ((r * 299 + g * 587 + b * 114) ~/ 1000).clamp(0, 255);
  for (final p in src) {
    hist[lum(p.r, p.g, p.b)]++;
  }
  int percentile(double f) {
    final want = (n * f).ceil();
    var acc = 0;
    for (var i = 0; i < 256; i++) {
      acc += hist[i];
      if (acc >= want) return i;
    }
    return 255;
  }

  final paper = percentile(0.5), ink = percentile(0.01);
  if (paper - ink < 40) return src;
  // A little below the paper level so paper texture and shading go white.
  final white = paper - (paper - ink) * 0.15, black = ink.toDouble();
  final span = white - black;
  final lut = List<int>.generate(256, (v) => (((v - black) / span).clamp(0.0, 1.0) * 255).round());
  final out = img.Image(width: src.width, height: src.height);
  for (final p in src) {
    out.setPixelRgb(p.x, p.y, lut[p.r.toInt()], lut[p.g.toInt()], lut[p.b.toInt()]);
  }
  return out;
}

/// Decoded, ready-to-compress copy of a picked photo.
class PreparedBase {
  const PreparedBase(this.jpeg, this.width, this.height, {required this.hadTransparency});

  /// High-quality JPEG (EXIF rotation applied, no alpha).
  final Uint8List jpeg;
  final int width;
  final int height;
  final bool hadTransparency;
}

/// Dart version of the "open photo" step (used for formats with alpha and
/// when the native decoder fails).
PreparedBase prepareBaseInDart(Uint8List bytes) {
  final peek = peekImageSize(bytes);
  if (peek != null && peek.width * peek.height > maxDartDecodePixels) {
    throw const UndecodableImage();
  }
  final raw = _decode(bytes);
  final transparent = usesTransparency(raw);
  final ready = readyForJpeg(raw);
  return PreparedBase(encodeJpeg(ready, 95), ready.width, ready.height, hadTransparency: transparent);
}

// ── PDF ──────────────────────────────────────────────────────────────────

/// One rasterised page: a JPEG and the page size in PDF points.
class PdfPageImage {
  const PdfPageImage(this.jpeg, this.widthPt, this.heightPt);

  final Uint8List jpeg;
  final double widthPt;
  final double heightPt;
}

/// Image-only PDF with one full-page JPEG per page. The JPEGs are embedded
/// as-is (DCT), so the file size is predictable.
Future<Uint8List> buildImagePdf(List<PdfPageImage> pages) async {
  final doc = PdfDocument();
  for (final p in pages) {
    final page = PdfPage(doc, pageFormat: PdfPageFormat(p.widthPt, p.heightPt));
    final image = PdfImage.jpeg(doc, image: p.jpeg);
    page.getGraphics().drawImage(image, 0, 0, p.widthPt, p.heightPt);
  }
  return doc.save();
}
