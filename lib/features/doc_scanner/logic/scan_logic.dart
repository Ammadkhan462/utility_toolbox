// Pure layout and naming logic for the Document Scanner (and the ID Card
// Scanner, which shares the units and file naming). No Flutter imports, so
// it runs in background isolates and plain unit tests.

import 'dart:math' as math;

// ── Units ────────────────────────────────────────────────────────────────────

/// PDF user space unit: 1 pt = 1/72 inch.
const double kPointsPerMm = 72 / 25.4;

double mmToPt(double mm) => mm * kPointsPerMm;

/// Paper size in millimetres (portrait).
class PaperMm {
  const PaperMm(this.width, this.height);

  final double width;
  final double height;

  PaperMm get landscape => width >= height ? this : PaperMm(height, width);
  PaperMm get portrait => width <= height ? this : PaperMm(height, width);

  @override
  bool operator ==(Object other) => other is PaperMm && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => 'PaperMm($width × $height)';
}

const PaperMm kA4Mm = PaperMm(210, 297);
const PaperMm kLetterMm = PaperMm(215.9, 279.4);

/// An axis-aligned box in PDF points, PDF style: origin at the bottom-left
/// of the page, y grows upwards.
class PdfBox {
  const PdfBox(this.left, this.bottom, this.width, this.height);

  final double left;
  final double bottom;
  final double width;
  final double height;

  double get right => left + width;
  double get top => bottom + height;

  @override
  String toString() => 'PdfBox(l: $left, b: $bottom, w: $width, h: $height)';
}

/// A box as a fraction (0–1) of an image, top-left origin — the shape of
/// the OCR line rectangles.
class NormBox {
  const NormBox(this.left, this.top, this.width, this.height);

  final double left;
  final double top;
  final double width;
  final double height;

  /// Clamped to the image so a box that spills over an edge stays on page.
  NormBox clamped() {
    final l = left.clamp(0.0, 1.0);
    final t = top.clamp(0.0, 1.0);
    final r = (left + width).clamp(0.0, 1.0);
    final b = (top + height).clamp(0.0, 1.0);
    return NormBox(l, t, math.max(0, r - l), math.max(0, b - t));
  }
}

// ── Page geometry ────────────────────────────────────────────────────────────

enum ScanPageSize { a4, letter, fit }

enum ScanQuality { small, standard, high }

enum ScanOutput { pdf, jpg }

/// Long side of a "Fit to image" page: the long side of A4, so a full
/// page scan keeps a familiar size in PDF readers and prints well.
final double kFitPageLongSidePt = mmToPt(297);

/// Page size in points for one scanned image. A4 / Letter follow the
/// image orientation (a landscape scan gets a landscape page).
({double width, double height}) pageSizeFor(ScanPageSize size, int imageWidth, int imageHeight) {
  final landscape = imageWidth > imageHeight;
  switch (size) {
    case ScanPageSize.a4:
    case ScanPageSize.letter:
      final paper = size == ScanPageSize.a4 ? kA4Mm : kLetterMm;
      final p = landscape ? paper.landscape : paper.portrait;
      return (width: mmToPt(p.width), height: mmToPt(p.height));
    case ScanPageSize.fit:
      final w = math.max(1, imageWidth).toDouble();
      final h = math.max(1, imageHeight).toDouble();
      final scale = kFitPageLongSidePt / math.max(w, h);
      return (width: w * scale, height: h * scale);
  }
}

/// Centres an image inside a page keeping its aspect ratio ("contain").
PdfBox fitImageOnPage({
  required double pageWidth,
  required double pageHeight,
  required int imageWidth,
  required int imageHeight,
  double margin = 0,
}) {
  final availW = math.max(1.0, pageWidth - 2 * margin);
  final availH = math.max(1.0, pageHeight - 2 * margin);
  final iw = math.max(1, imageWidth).toDouble();
  final ih = math.max(1, imageHeight).toDouble();
  final scale = math.min(availW / iw, availH / ih);
  final w = iw * scale;
  final h = ih * scale;
  return PdfBox((pageWidth - w) / 2, (pageHeight - h) / 2, w, h);
}

// ── Invisible OCR text layer ─────────────────────────────────────────────────

/// Where to draw one recognised line so that its (invisible) glyphs cover
/// the words in the picture: selection and search highlights then land on
/// the right spot in any PDF reader.
class TextPlacement {
  const TextPlacement({required this.x, required this.baseline, required this.fontSize, required this.hScale});

  final double x;
  final double baseline;
  final double fontSize;

  /// Horizontal scaling (1 = natural width) that stretches the string to
  /// the width of the line box.
  final double hScale;
}

/// Maps an OCR line box (fractions of the image, top-left origin) onto the
/// [image] box on the PDF page (points, bottom-left origin).
///
/// [ascent] and [descent] are the font's in em units (descent negative),
/// [advanceEm] is the natural width of the string in em units.
/// Returns null for boxes too small to be useful.
TextPlacement? placeTextLine({
  required NormBox box,
  required PdfBox image,
  required double ascent,
  required double descent,
  required double advanceEm,
}) {
  final b = box.clamped();
  final boxW = b.width * image.width;
  final boxH = b.height * image.height;
  if (boxW < 1 || boxH < 1) return null;
  final em = ascent - descent;
  if (em <= 0) return null;

  final fontSize = boxH / em;
  final boxBottom = image.bottom + (1 - (b.top + b.height)) * image.height;
  final baseline = boxBottom + (-descent) * fontSize;
  final natural = advanceEm * fontSize;
  final hScale = natural <= 0 ? 1.0 : (boxW / natural).clamp(0.05, 20.0);
  return TextPlacement(x: image.left + b.left * image.width, baseline: baseline, fontSize: fontSize, hScale: hScale);
}

// ── Image sizes & quality ────────────────────────────────────────────────────

class QualityPreset {
  const QualityPreset({required this.maxLongSide, required this.jpegQuality});

  /// Null = keep the scanner's full resolution.
  final int? maxLongSide;
  final int jpegQuality;
}

QualityPreset qualityPreset(ScanQuality q) => switch (q) {
  ScanQuality.small => const QualityPreset(maxLongSide: 1400, jpegQuality: 60),
  ScanQuality.standard => const QualityPreset(maxLongSide: 2000, jpegQuality: 80),
  ScanQuality.high => const QualityPreset(maxLongSide: null, jpegQuality: 92),
};

/// Size after shrinking so the long side is at most [maxLongSide] (never
/// enlarges). Both sides stay at least 1.
({int width, int height}) downscaleTarget(int width, int height, int? maxLongSide) {
  final w = math.max(1, width);
  final h = math.max(1, height);
  final long = math.max(w, h);
  if (maxLongSide == null || long <= maxLongSide) return (width: w, height: h);
  final scale = maxLongSide / long;
  return (width: math.max(1, (w * scale).round()), height: math.max(1, (h * scale).round()));
}

// ── File names ───────────────────────────────────────────────────────────────

String _two(int n) => n.toString().padLeft(2, '0');

/// "Scan 2026-12-03 14-05" — sortable, readable, no characters that file
/// systems reject. Digits are always ASCII so names sort the same in
/// every language.
String defaultScanName(String prefix, DateTime t) {
  final date = '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';
  final time = '${_two(t.hour)}-${_two(t.minute)}';
  final p = prefix.trim();
  return p.isEmpty ? '$date $time' : '$p $date $time';
}

final _illegalChars = RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]');
final _spaces = RegExp(r'\s+');
final _knownExt = RegExp(r'\.(pdf|jpe?g|png)$', caseSensitive: false);

/// Cleans a user-typed file name (without extension). Falls back to
/// [fallback] when nothing usable is left.
String sanitizeFileName(String input, {required String fallback, int maxLength = 80}) {
  var s = input.replaceAll(_illegalChars, ' ').replaceAll(_spaces, ' ').trim();
  s = s.replaceFirst(_knownExt, '').trim();
  // Leading/trailing dots make hidden or odd files on Android.
  s = s.replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
  if (s.runes.length > maxLength) {
    s = String.fromCharCodes(s.runes.take(maxLength)).trim();
  }
  return s.isEmpty ? fallback : s;
}

/// "Name 1", "Name 2" … for exported page images.
String pageImageName(String base, int index, int count) => count <= 1 ? base : '$base ${index + 1}';

// ── Text encoding & fonts for the OCR layer ──────────────────────────────────

const _latin1Fallbacks = {
  0x2018: "'", 0x2019: "'", 0x201A: "'", 0x201B: "'", //
  0x201C: '"', 0x201D: '"', 0x201E: '"', 0x201F: '"',
  0x2010: '-', 0x2011: '-', 0x2012: '-', 0x2013: '-', 0x2014: '-', 0x2015: '-', 0x2212: '-',
  0x2026: '...', 0x2022: '·', 0x00A0: ' ', 0x2002: ' ', 0x2003: ' ', 0x2009: ' ', 0x200B: '',
  0x2032: "'", 0x2033: '"', 0xFB01: 'fi', 0xFB02: 'fl',
};

/// Replaces common typographic punctuation with Latin-1 look-alikes so
/// more lines can use the built-in Helvetica (which only encodes Latin-1).
String normalizeForLatin1(String s) {
  if (s.runes.every((r) => r < 0x100)) return s;
  final b = StringBuffer();
  for (final r in s.runes) {
    final rep = _latin1Fallbacks[r];
    if (rep != null) {
      b.write(rep);
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString();
}

bool isLatin1(String s) => s.runes.every((r) => r < 0x100);

/// Writing-system groups that need different fallback fonts.
enum TextScript { latin1, devanagari, cjk, other }

bool _isCjk(int r) =>
    (r >= 0x1100 && r <= 0x11FF) || // Hangul Jamo
    (r >= 0x2E80 && r <= 0x2FDF) || // CJK radicals
    (r >= 0x3000 && r <= 0x303F) || // CJK punctuation
    (r >= 0x3040 && r <= 0x30FF) || // Hiragana, Katakana
    (r >= 0x3130 && r <= 0x318F) || // Hangul compatibility Jamo
    (r >= 0x3400 && r <= 0x4DBF) || // CJK ext A
    (r >= 0x4E00 && r <= 0x9FFF) || // CJK unified
    (r >= 0xAC00 && r <= 0xD7AF) || // Hangul syllables
    (r >= 0xF900 && r <= 0xFAFF) || // CJK compatibility
    (r >= 0xFF00 && r <= 0xFFEF); // Half/full width forms

bool _isDevanagari(int r) => (r >= 0x0900 && r <= 0x097F) || (r >= 0xA8E0 && r <= 0xA8FF) || r == 0x20B9;

/// The script that decides which font a line needs. Latin-1-only lines
/// are [TextScript.latin1]; otherwise the first non-Latin-1 character
/// decides.
TextScript scriptOf(String s) {
  for (final r in s.runes) {
    if (r < 0x100) continue;
    if (_isDevanagari(r)) return TextScript.devanagari;
    if (_isCjk(r)) return TextScript.cjk;
    return TextScript.other;
  }
  return TextScript.latin1;
}

/// Picks system font files (by file name) worth trying for [script], best
/// first. Only single-font .ttf/.otf files qualify (collections can't be
/// embedded); the caller still checks each file really is TrueType.
List<String> fontCandidates(TextScript script, Iterable<String> fileNames) {
  final names = fileNames.where((n) {
    final lower = n.toLowerCase();
    return (lower.endsWith('.ttf') || lower.endsWith('.otf')) && !lower.contains('bold') && !lower.contains('italic');
  }).toList();

  int rank(String n, List<String> preferred) {
    for (var i = 0; i < preferred.length; i++) {
      if (n.toLowerCase().contains(preferred[i])) return i;
    }
    return preferred.length;
  }

  List<String> pick(bool Function(String lower) keep, List<String> preferred) {
    final out = names.where((n) => keep(n.toLowerCase())).toList()
      ..sort((a, b) {
        final c = rank(a, preferred).compareTo(rank(b, preferred));
        return c != 0 ? c : a.compareTo(b);
      });
    return out;
  }

  switch (script) {
    case TextScript.latin1:
      return const [];
    case TextScript.devanagari:
      return pick((n) => n.contains('devanagari') && !n.contains('serif'), [
        'devanagari-regular',
        'devanagari-vf',
        'devanagariui-regular',
        'devanagariui-vf',
      ]);
    case TextScript.cjk:
      return pick(
        (n) =>
            n.contains('cjk') ||
            n.contains('droidsansfallback') ||
            n.contains('sanssc') ||
            n.contains('sansjp') ||
            n.contains('sanskr'),
        ['droidsansfallbackfull', 'droidsansfallback', 'cjk'],
      );
    case TextScript.other:
      return pick(
        (n) =>
            n == 'roboto-regular.ttf' ||
            n == 'robotostatic-regular.ttf' ||
            n == 'notosans-regular.ttf' ||
            n == 'droidsans.ttf',
        ['robotostatic-regular', 'roboto-regular', 'notosans-regular', 'droidsans'],
      );
  }
}

/// True when [header] (the first bytes of a font file) is a plain
/// TrueType font — the only kind the PDF writer can subset and embed.
bool isTrueTypeHeader(List<int> header) =>
    header.length >= 4 && header[0] == 0x00 && header[1] == 0x01 && header[2] == 0x00 && header[3] == 0x00;

// ── Page list editing ────────────────────────────────────────────────────────

/// Moves the item at [from] to index [to] (indices in the list before the
/// move), returning a new list.
List<T> moveItem<T>(List<T> list, int from, int to) {
  if (from < 0 || from >= list.length) return List.of(list);
  final out = List.of(list);
  final item = out.removeAt(from);
  out.insert(to.clamp(0, out.length), item);
  return out;
}

/// Normalises quarter turns to 0..3 (negative turns rotate left).
int addQuarterTurns(int turns, int by) => ((turns + by) % 4 + 4) % 4;

/// One scanned page in the review list. [id] stays the same when the page
/// moves or rotates, so caches (thumbnails, OCR, prepared JPEGs) survive.
class ScanPage {
  const ScanPage(this.id, this.path, {this.turns = 0});

  final int id;

  /// The scanner's JPEG (never modified).
  final String path;

  /// Clockwise quarter turns applied on export.
  final int turns;

  ScanPage rotated(int by) => ScanPage(id, path, turns: addQuarterTurns(turns, by));

  /// Text recognition depends on the orientation, not on the quality.
  String get ocrKey => '$id:$turns';
}

/// Identifies one export so Save, Share and the hand-offs reuse the same
/// file until something that affects the output changes.
String exportSignature({
  required ScanOutput output,
  required ScanPageSize pageSize,
  required ScanQuality quality,
  required bool searchable,
  required String name,
  required List<ScanPage> pages,
}) {
  final order = pages.map((p) => p.ocrKey).join(',');
  final sizePart = output == ScanOutput.pdf ? pageSize.name : '-';
  final textPart = output == ScanOutput.pdf && searchable ? 'text' : 'plain';
  return '${output.name}|$sizePart|${quality.name}|$textPart|$name|$order';
}
