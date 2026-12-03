/// Pure helpers for "Compress to Exact Size": size units, target chips, file
/// type sniffing, JPEG header parsing, exact-dimension fit math and output
/// names. No Flutter imports, so it runs in isolates and is unit tested.
library;

import 'dart:math' as math;
import 'dart:typed_data';

// ── Sizes ────────────────────────────────────────────────────────────────

/// Bytes per "KB". Upload portals check either 50 × 1000 or 50 × 1024
/// bytes; a file of at most 50 000 bytes passes both, and Android's own
/// file manager shows it as "50 KB".
const bytesPerKb = 1000;
const bytesPerMb = 1000 * 1000;

enum SizeUnit { kb, mb }

int toBytes(double value, SizeUnit unit) => (value * (unit == SizeUnit.kb ? bytesPerKb : bytesPerMb)).floor();

/// Quick target chips, in bytes.
const targetPresets = <int>[
  10 * bytesPerKb,
  20 * bytesPerKb,
  50 * bytesPerKb,
  100 * bytesPerKb,
  200 * bytesPerKb,
  500 * bytesPerKb,
  1 * bytesPerMb,
  2 * bytesPerMb,
];

/// Chips worth showing for a file of [fileBytes]: only targets smaller than
/// the file (a bigger one needs no work). Always returns at least the
/// smallest few so a tiny file still has something to tap.
List<int> chipsFor(int fileBytes) {
  final smaller = targetPresets.where((t) => t < fileBytes).toList();
  if (smaller.length >= 3) return smaller;
  return targetPresets.take(3).toList();
}

/// Smallest target we accept (anything lower can't hold a valid JPEG/PDF).
const minTargetBytes = 2 * bytesPerKb;

/// "48.7 KB", "1.2 MB", "820 B" (decimal units, see [bytesPerKb]).
String formatBytes(int bytes) {
  if (bytes < bytesPerKb) return '$bytes B';
  if (bytes < bytesPerMb) {
    final kb = bytes / bytesPerKb;
    return '${kb >= 100 ? kb.round() : _trim(kb.toStringAsFixed(1))} KB';
  }
  return '${_trim((bytes / bytesPerMb).toStringAsFixed(bytes >= 10 * bytesPerMb ? 0 : 1))} MB';
}

/// Short label for a target: "50 KB", "1 MB", "1.5 MB".
String targetLabel(int bytes) {
  if (bytes >= bytesPerMb && bytes % (bytesPerMb ~/ 10) == 0) {
    return '${_trim((bytes / bytesPerMb).toStringAsFixed(1))} MB';
  }
  return '${_trim((bytes / bytesPerKb).toStringAsFixed(1))} KB';
}

/// File-name friendly version of [targetLabel]: "50kb", "1mb", "1_5mb".
String targetSlug(int bytes) => targetLabel(bytes).toLowerCase().replaceAll(' ', '').replaceAll('.', '_');

String _trim(String s) => s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;

/// Whole percent saved going from [before] to [after] (0 when it grew).
int percentSaved(int before, int after) {
  if (before <= 0 || after >= before) return 0;
  return ((before - after) * 100 / before).round().clamp(0, 99);
}

/// Parses a user-typed number ("50", "1.5", "1,5"). Null when invalid.
double? parseAmount(String text) {
  final v = double.tryParse(text.trim().replaceAll(',', '.'));
  if (v == null || v.isNaN || v <= 0) return null;
  return v;
}

// ── File kinds ───────────────────────────────────────────────────────────

enum FileKind { jpeg, png, webp, gif, bmp, heic, pdf, unknown }

/// Detects the file type from its first bytes (falls back to [fileName]'s
/// extension when the header is unknown).
FileKind sniffKind(Uint8List head, {String fileName = ''}) {
  bool at(int offset, List<int> sig) {
    if (head.length < offset + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (head[offset + i] != sig[i]) return false;
    }
    return true;
  }

  if (at(0, const [0x25, 0x50, 0x44, 0x46])) return FileKind.pdf; // %PDF
  if (at(0, const [0xFF, 0xD8, 0xFF])) return FileKind.jpeg;
  if (at(0, const [0x89, 0x50, 0x4E, 0x47])) return FileKind.png;
  if (at(0, const [0x52, 0x49, 0x46, 0x46]) && at(8, const [0x57, 0x45, 0x42, 0x50])) {
    return FileKind.webp;
  }
  if (at(0, const [0x47, 0x49, 0x46, 0x38])) return FileKind.gif;
  if (at(0, const [0x42, 0x4D])) return FileKind.bmp;
  if (at(4, const [0x66, 0x74, 0x79, 0x70])) return FileKind.heic; // ....ftyp
  // Some PDFs carry a few junk bytes before the header.
  final scan = math.min(head.length - 4, 1024);
  for (var i = 1; i <= scan; i++) {
    if (at(i, const [0x25, 0x50, 0x44, 0x46])) return FileKind.pdf;
  }
  final ext = fileName.toLowerCase().split('.').last;
  return switch (ext) {
    'pdf' => FileKind.pdf,
    'jpg' || 'jpeg' => FileKind.jpeg,
    'png' => FileKind.png,
    'webp' => FileKind.webp,
    'heic' || 'heif' => FileKind.heic,
    _ => FileKind.unknown,
  };
}

/// Formats that may carry transparency, which the native JPEG encoder would
/// turn black; they are decoded in Dart and flattened onto white instead.
bool mayHaveAlpha(FileKind kind) => kind == FileKind.png || kind == FileKind.webp || kind == FileKind.gif;

/// Formats upload portals accept as-is when the file is already small.
bool keepAsIsOk(FileKind kind) => kind == FileKind.jpeg || kind == FileKind.png;

/// Width and height from a JPEG's SOF marker, or null if [bytes] isn't a
/// readable JPEG.
({int width, int height})? jpegSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < bytes.length) {
    if (bytes[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = bytes[i + 1];
    if (marker == 0xFF) {
      i++;
      continue;
    }
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xD9 || marker == 0xDA) return null;
    final len = (bytes[i + 2] << 8) | bytes[i + 3];
    final isSof = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
    if (isSof) {
      final h = (bytes[i + 5] << 8) | bytes[i + 6];
      final w = (bytes[i + 7] << 8) | bytes[i + 8];
      if (w == 0 || h == 0) return null;
      return (width: w, height: h);
    }
    i += 2 + len;
  }
  return null;
}

// ── Exact dimensions ─────────────────────────────────────────────────────

/// What to do when the requested size has a different shape than the photo.
enum FitMode {
  /// Fill the whole frame and trim the edges that stick out.
  crop,

  /// Show the whole photo and fill the empty bands with white.
  pad,
}

/// How to turn a [srcW]×[srcH] image into exactly [dstW]×[dstH].
///
/// For [FitMode.crop], `crop` is the centred source rectangle to keep, which
/// is then resized to the full frame. For [FitMode.pad], the whole source is
/// resized to `drawW`×`drawH` and drawn at (`dx`, `dy`) on a white frame.
class FitPlan {
  const FitPlan({
    required this.cropX,
    required this.cropY,
    required this.cropW,
    required this.cropH,
    required this.drawW,
    required this.drawH,
    required this.dx,
    required this.dy,
  });

  final int cropX, cropY, cropW, cropH;
  final int drawW, drawH, dx, dy;
}

FitPlan planFit(int srcW, int srcH, int dstW, int dstH, FitMode mode) {
  if (srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0) {
    throw ArgumentError('sizes must be positive');
  }
  if (mode == FitMode.crop) {
    // Largest centred source rect with the target's aspect ratio.
    final srcAspect = srcW / srcH, dstAspect = dstW / dstH;
    int cw = srcW, ch = srcH;
    if (srcAspect > dstAspect) {
      cw = math.max(1, (srcH * dstAspect).round()).clamp(1, srcW);
    } else {
      ch = math.max(1, (srcW / dstAspect).round()).clamp(1, srcH);
    }
    return FitPlan(
      cropX: (srcW - cw) ~/ 2,
      cropY: (srcH - ch) ~/ 2,
      cropW: cw,
      cropH: ch,
      drawW: dstW,
      drawH: dstH,
      dx: 0,
      dy: 0,
    );
  }
  final s = math.min(dstW / srcW, dstH / srcH);
  final w = (srcW * s).round().clamp(1, dstW);
  final h = (srcH * s).round().clamp(1, dstH);
  return FitPlan(
    cropX: 0,
    cropY: 0,
    cropW: srcW,
    cropH: srcH,
    drawW: w,
    drawH: h,
    dx: (dstW - w) ~/ 2,
    dy: (dstH - h) ~/ 2,
  );
}

/// Height that keeps [srcW]:[srcH] for a given [width] (at least 1).
int heightForWidth(int srcW, int srcH, int width) => math.max(1, (width * srcH / srcW).round());

int widthForHeight(int srcW, int srcH, int height) => math.max(1, (height * srcW / srcH).round());

/// Biggest side we accept for exact dimensions.
const maxExactSide = 8000;

/// Common form sizes (pixels).
enum DimPreset {
  formPhoto(200, 230),
  signature(140, 60),
  passport(413, 531),
  square(600, 600),
  thumb(240, 240);

  const DimPreset(this.width, this.height);
  final int width, height;
}

// ── Downscaled decode ────────────────────────────────────────────────────

/// Longest side kept when a photo is first opened. Plenty for any upload
/// target up to a few MB, and keeps a 50 MP photo from filling memory.
const maxWorkingLongSide = 4096;

/// Power-of-two decode subsampling that keeps the long side at least
/// [minLongSide], so Android can decode a 50 MP photo without loading every
/// pixel.
int sampleSizeFor(int width, int height, {int minLongSide = maxWorkingLongSide}) {
  final long = math.max(width, height);
  var s = 1;
  while (long ~/ (s * 2) >= minLongSide) {
    s *= 2;
  }
  return s;
}

/// Size after capping the long side at [max] (never upscales).
({int width, int height}) capLongSide(int width, int height, {int max = maxWorkingLongSide}) {
  final long = math.max(width, height);
  if (long <= max) return (width: width, height: height);
  final s = max / long;
  return (width: math.max(1, (width * s).round()), height: math.max(1, (height * s).round()));
}

// ── Names ────────────────────────────────────────────────────────────────

/// "IMG_2034_50kb" from "/x/IMG_2034.HEIC" and a 50 KB target.
String outputBaseName(String sourcePath, int targetBytes, {String fallback = 'file'}) {
  final name = sourcePath.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  var base = dot >= 0 ? name.substring(0, dot) : name;
  base = base.replaceAll(RegExp(r'[^\w\-]+'), '_').replaceAll(RegExp(r'_+'), '_');
  base = base.replaceAll(RegExp(r'^_|_$'), '');
  if (base.isEmpty) base = fallback;
  if (base.length > 60) base = base.substring(0, 60);
  return '${base}_${targetSlug(targetBytes)}';
}

// ── PDF ──────────────────────────────────────────────────────────────────

/// Up to [count] page indexes spread evenly over [pageCount] pages, always
/// including the first and the last. Used to estimate the size of a long
/// document without encoding every page on every try.
List<int> samplePages(int pageCount, {int count = 6}) {
  if (pageCount <= count) return [for (var i = 0; i < pageCount; i++) i];
  final out = <int>{};
  for (var i = 0; i < count; i++) {
    out.add((i * (pageCount - 1) / (count - 1)).round());
  }
  return out.toList()..sort();
}

/// Bytes a rebuilt image-only PDF adds on top of its JPEGs (measured with
/// the `pdf` package, rounded up).
int pdfOverheadBytes(int pageCount) => 1200 + 420 * pageCount;

/// Estimated size of a whole PDF from the JPEG sizes of [sampleBytes]
/// pages out of [pageCount].
int estimatePdfBytes(List<int> sampleBytes, int pageCount) {
  if (sampleBytes.isEmpty) return pdfOverheadBytes(pageCount);
  final sum = sampleBytes.fold<int>(0, (a, b) => a + b);
  return (sum * pageCount / sampleBytes.length).ceil() + pdfOverheadBytes(pageCount);
}

/// Render resolution used for rasterised PDF pages before scaling down.
const pdfBaseDpi = 150.0;

/// Lowest resolution we go to: below this text stops being readable.
const pdfMinDpi = 50.0;

/// Pixels per rendered page we never exceed (posters, huge scans).
const pdfMaxPagePixels = 5 * 1000 * 1000;

/// Render resolution for a PDF of [pageCount] pages that must fit
/// [targetBytes]. A small budget per page can't use fine detail anyway, so
/// we render at a lower DPI and save time and memory. [maxPageAreaSqIn] is
/// the biggest page's area in square inches (A4 ≈ 96.7).
double pdfBaseDpiFor({required int targetBytes, required int pageCount, double maxPageAreaSqIn = 96.7}) {
  final perPage = targetBytes / math.max(1, pageCount);
  final byBudget = perPage >= 150 * bytesPerKb
      ? pdfBaseDpi
      : perPage >= 40 * bytesPerKb
      ? 120.0
      : 100.0;
  final byArea = math.sqrt(pdfMaxPagePixels / math.max(1.0, maxPageAreaSqIn));
  return math.max(pdfMinDpi, math.min(byBudget, byArea)).floorToDouble();
}

/// Grows a JPEG to [size] bytes by inserting comment (COM) segments right
/// after the start marker. The picture is untouched; this only helps with
/// forms that reject files below a minimum size (e.g. "10–20 KB" for a
/// plain signature that compresses to 4 KB). Returns [jpeg] unchanged when
/// it isn't a JPEG or is already big enough.
Uint8List padJpeg(Uint8List jpeg, int size) {
  if (jpeg.length >= size || jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return jpeg;
  final out = BytesBuilder(copy: false)..add(jpeg.sublist(0, 2));
  var missing = size - jpeg.length;
  while (missing > 0) {
    // Each segment: FF FE + 2 length bytes (counting themselves) + payload.
    final payload = math.max(0, math.min(missing - 4, 65533));
    final len = payload + 2;
    out
      ..addByte(0xFF)
      ..addByte(0xFE)
      ..addByte(len >> 8)
      ..addByte(len & 0xFF)
      ..add(Uint8List(payload)..fillRange(0, payload, 0x20));
    missing -= payload + 4;
  }
  out.add(jpeg.sublist(2));
  return out.takeBytes();
}
