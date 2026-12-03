/// Pure geometry for the Passport & ID photo maker: physical sizes, head
/// guides, the editor transform → export mapping, print-sheet tiling and a
/// rough head estimate from a subject mask. No Flutter imports, so all of it
/// runs inside `compute()` isolates and is unit tested.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Photos and print sheets are exported at this resolution.
const exportDpi = 300;
const mmPerInch = 25.4;

/// Millimetres → whole pixels at [dpi] (never below 1).
int mmToPx(double mm, {int dpi = exportDpi}) => math.max(1, (mm / mmPerInch * dpi).round());

/// Pixels → millimetres at [dpi].
double pxToMm(num px, {int dpi = exportDpi}) => px / dpi * mmPerInch;

// ── Photo spec & head guides ──────────────────────────────────────────────

/// Physical photo size plus where the head should sit.
class PhotoSpec {
  const PhotoSpec({
    required this.widthMm,
    required this.heightMm,
    required this.headMinMm,
    required this.headMaxMm,
    this.topGapMm,
  });

  /// A size without official head rules: the head takes a share of the
  /// height that suits the shape (square photos show more shoulders).
  factory PhotoSpec.generic(double widthMm, double heightMm) {
    final square = widthMm / heightMm >= 0.9;
    final (lo, hi) = square ? (0.50, 0.66) : (0.62, 0.74);
    return PhotoSpec(widthMm: widthMm, heightMm: heightMm, headMinMm: heightMm * lo, headMaxMm: heightMm * hi);
  }

  final double widthMm, heightMm;

  /// Allowed head height (chin to top of head, hair included), in mm.
  final double headMinMm, headMaxMm;

  /// Space above the head; null = derived from the head size.
  final double? topGapMm;

  double get aspect => widthMm / heightMm;
  double get headMidMm => (headMinMm + headMaxMm) / 2;

  /// Gap between the top edge and the top of the head. By default 40% of
  /// the free height goes above the head, 60% below the chin for the neck
  /// and shoulders, which keeps the eyes a little above the middle.
  double get topGap => topGapMm ?? (heightMm - headMidMm) * 0.4;

  int widthPx({int dpi = exportDpi}) => mmToPx(widthMm, dpi: dpi);
  int heightPx({int dpi = exportDpi}) => mmToPx(heightMm, dpi: dpi);

  @override
  bool operator ==(Object other) =>
      other is PhotoSpec &&
      other.widthMm == widthMm &&
      other.heightMm == heightMm &&
      other.headMinMm == headMinMm &&
      other.headMaxMm == headMaxMm &&
      other.topGapMm == topGapMm;

  @override
  int get hashCode => Object.hash(widthMm, heightMm, headMinMm, headMaxMm, topGapMm);
}

/// Guide positions as fractions of the photo (0 = top/left, 1 = bottom/right).
class HeadGuide {
  const HeadGuide({required this.crown, required this.chinMin, required this.chinMax, required this.faceWidth});

  /// Top-of-head line.
  final double crown;

  /// Chin zone: the chin should sit between these two lines.
  final double chinMin, chinMax;

  /// Width of the face oval as a fraction of the photo width.
  final double faceWidth;

  double get chinMid => (chinMin + chinMax) / 2;
}

HeadGuide guideFor(PhotoSpec spec) {
  final h = spec.heightMm;
  final top = spec.topGap;
  // A face (with ears, without hair volume) is about 0.72 × its height wide.
  final face = (spec.headMidMm * 0.72 / spec.widthMm).clamp(0.2, 0.9);
  return HeadGuide(
    crown: (top / h).clamp(0.0, 1.0),
    chinMin: ((top + spec.headMinMm) / h).clamp(0.0, 1.0),
    chinMax: ((top + spec.headMaxMm) / h).clamp(0.0, 1.0),
    faceWidth: face,
  );
}

// ── Editor transform ──────────────────────────────────────────────────────

/// How the photo sits in the frame. Units are "frame widths": the frame is
/// 1 wide and `1 / aspect` tall. At [scale] 1 the photo just covers the
/// frame; [dx]/[dy] move the photo's centre from the frame's centre;
/// [rotation] is in radians, clockwise on screen.
class EditTransform {
  const EditTransform({this.scale = 1, this.dx = 0, this.dy = 0, this.rotation = 0});

  static const identity = EditTransform();

  static const minScale = 0.4;
  static const maxScale = 10.0;
  static const maxRotation = 20 * math.pi / 180;

  final double scale, dx, dy, rotation;

  EditTransform copyWith({double? scale, double? dx, double? dy, double? rotation}) => EditTransform(
    scale: scale ?? this.scale,
    dx: dx ?? this.dx,
    dy: dy ?? this.dy,
    rotation: rotation ?? this.rotation,
  );

  EditTransform clamped() => EditTransform(
    scale: scale.clamp(minScale, maxScale),
    dx: dx.clamp(-3.0, 3.0),
    dy: dy.clamp(-3.0, 3.0),
    rotation: rotation.clamp(-maxRotation, maxRotation),
  );

  static EditTransform lerp(EditTransform a, EditTransform b, double t) => EditTransform(
    scale: a.scale + (b.scale - a.scale) * t,
    dx: a.dx + (b.dx - a.dx) * t,
    dy: a.dy + (b.dy - a.dy) * t,
    rotation: a.rotation + (b.rotation - a.rotation) * t,
  );

  @override
  bool operator ==(Object other) =>
      other is EditTransform && other.scale == scale && other.dx == dx && other.dy == dy && other.rotation == rotation;

  @override
  int get hashCode => Object.hash(scale, dx, dy, rotation);
}

/// Frame units per source pixel at scale 1 ("cover" fit).
double coverScale(int imageW, int imageH, double aspect) => math.max(1 / imageW, (1 / aspect) / imageH);

/// New transform for a pinch/drag/rotate gesture, keeping the photo point
/// that was under [focalStart] under [focalNow]. Focal points are in frame
/// units (origin top-left); [scaleDelta]/[rotationDelta] are relative to
/// [start].
EditTransform applyGesture({
  required EditTransform start,
  required double aspect,
  required ({double x, double y}) focalStart,
  required ({double x, double y}) focalNow,
  double scaleDelta = 1,
  double rotationDelta = 0,
}) {
  final cx = 0.5, cy = 0.5 / aspect;
  final target = start.copyWith(scale: start.scale * scaleDelta, rotation: start.rotation + rotationDelta).clamped();
  // Effective change after clamping.
  final s = target.scale / start.scale;
  final r = target.rotation - start.rotation;
  final vx = focalStart.x - (cx + start.dx);
  final vy = focalStart.y - (cy + start.dy);
  final cos = math.cos(r), sin = math.sin(r);
  final rx = (cos * vx - sin * vy) * s;
  final ry = (sin * vx + cos * vy) * s;
  return target.copyWith(dx: focalNow.x - cx - rx, dy: focalNow.y - cy - ry).clamped();
}

/// Affine map: `sx = a·x + b·y + c`, `sy = d·x + e·y + f`.
class Affine2D {
  const Affine2D(this.a, this.b, this.c, this.d, this.e, this.f);

  final double a, b, c, d, e, f;

  ({double x, double y}) apply(double x, double y) => (x: a * x + b * y + c, y: d * x + e * y + f);

  /// Source pixels covered by one output pixel (length scale).
  double get footprint => math.sqrt((a * e - b * d).abs());

  /// Same map when the source is resized by (sx, sy) (new = old × s).
  Affine2D scaledSource(double sx, double sy) => Affine2D(a * sx, b * sx, c * sx, d * sy, e * sy, f * sy);
}

/// Maps a point in the output photo ([outW]×[outH] px, continuous
/// coordinates) to the source image ([imageW]×[imageH] px).
Affine2D outputToSource({
  required EditTransform t,
  required int imageW,
  required int imageH,
  required double aspect,
  required int outW,
  required int outH,
}) {
  final fh = 1 / aspect;
  final k = coverScale(imageW, imageH, aspect) * t.scale;
  final cos = math.cos(t.rotation), sin = math.sin(t.rotation);
  final ux = 1 / outW, uy = fh / outH;
  final ox = -0.5 - t.dx, oy = -fh / 2 - t.dy;
  // p = R(-θ)·(f − centre − offset) / k + imageCentre
  return Affine2D(
    cos * ux / k,
    sin * uy / k,
    (cos * ox + sin * oy) / k + imageW / 2,
    -sin * ux / k,
    cos * uy / k,
    (-sin * ox + cos * oy) / k + imageH / 2,
  );
}

/// Bounding box, in source pixels, of what ends up in the photo.
({double left, double top, double width, double height}) cropRectFor({
  required EditTransform t,
  required int imageW,
  required int imageH,
  required double aspect,
  required int outW,
  required int outH,
}) {
  final m = outputToSource(t: t, imageW: imageW, imageH: imageH, aspect: aspect, outW: outW, outH: outH);
  final pts = [
    m.apply(0, 0),
    m.apply(outW.toDouble(), 0),
    m.apply(0, outH.toDouble()),
    m.apply(outW.toDouble(), outH.toDouble()),
  ];
  final xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
  final left = xs.reduce(math.min), top = ys.reduce(math.min);
  return (left: left, top: top, width: xs.reduce(math.max) - left, height: ys.reduce(math.max) - top);
}

/// True when the photo covers the whole frame (no empty corners).
bool coversFrame({required EditTransform t, required int imageW, required int imageH, required double aspect}) {
  const n = 100;
  final outH = (n / aspect).round();
  final m = outputToSource(t: t, imageW: imageW, imageH: imageH, aspect: aspect, outW: n, outH: outH);
  for (final p in [(0.0, 0.0), (n.toDouble(), 0.0), (0.0, outH.toDouble()), (n.toDouble(), outH.toDouble())]) {
    final s = m.apply(p.$1, p.$2);
    if (s.x < -0.5 || s.y < -0.5 || s.x > imageW + 0.5 || s.y > imageH + 0.5) return false;
  }
  return true;
}

// ── Head estimate (from the subject mask) ─────────────────────────────────

class HeadEstimate {
  const HeadEstimate({required this.centerX, required this.crownY, required this.chinY});

  /// Source pixels.
  final double centerX, crownY, chinY;

  double get height => chinY - crownY;
}

/// Rough head position from an 8-bit subject mask: the top of the subject
/// is the crown, the narrowest row between the head and the shoulders is
/// the chin/neck. With long hair (no narrowing) the head height is taken
/// from the head width. Good enough to place the photo automatically; the
/// user fine-tunes it. Returns null when no clear subject is found.
HeadEstimate? estimateHead(Uint8List alpha, int width, int height) {
  if (alpha.length != width * height || width < 8 || height < 8) return null;
  final minRun = math.max(2, width ~/ 200);
  final left = List<int>.filled(height, -1);
  final right = List<int>.filled(height, -1);
  for (var y = 0; y < height; y++) {
    final row = y * width;
    var count = 0, l = -1, r = -1;
    for (var x = 0; x < width; x++) {
      if (alpha[row + x] >= 128) {
        count++;
        if (l < 0) l = x;
        r = x;
      }
    }
    if (count >= minRun) {
      left[y] = l;
      right[y] = r;
    }
  }
  int w(int y) => left[y] < 0 ? 0 : right[y] - left[y] + 1;

  var crown = -1;
  for (var y = 0; y < height; y++) {
    if (w(y) > 0) {
      crown = y;
      break;
    }
  }
  if (crown < 0 || crown > height * 0.8) return null;

  // Head width: widest row before the outline starts to grow fast
  // (shoulders), looking at most ~1.6 head-widths down.
  var headW = 0;
  var y = crown;
  for (; y < height; y++) {
    final wy = w(y);
    if (wy == 0) break;
    if (headW > 0 && y - crown > headW * 0.8 && wy > headW * 1.3) break;
    if (y - crown > math.max(headW, width ~/ 10) * 1.6) break;
    if (wy > headW) headW = wy;
  }
  if (headW < width * 0.04) return null;

  // Chin: the narrowest row between 0.8 and 1.8 head-widths below the
  // crown, if it is clearly narrower than the head.
  final from = (crown + headW * 0.8).round();
  final to = math.min(height - 1, (crown + headW * 1.8).round());
  var minW = headW, minY = -1;
  for (var yy = from; yy <= to; yy++) {
    final wy = w(yy);
    if (wy == 0) break;
    if (wy > headW * 1.35) break; // shoulders reached
    if (wy < minW) {
      minW = wy;
      minY = yy;
    }
  }
  double headH;
  if (minY > 0 && minW < headW * 0.78) {
    // The outline stops narrowing where the jaw line meets the neck, at
    // about 90% of the head height (the chin tip is a little lower).
    var junction = minY;
    for (var yy = from; yy <= minY; yy++) {
      if (w(yy) <= minW * 1.04) {
        junction = yy;
        break;
      }
    }
    headH = (junction - crown) / 0.9;
  } else {
    // No neck visible (long hair, collar): head ≈ 1.3 × its width.
    headH = headW * 1.3;
  }
  headH = headH.clamp(height * 0.05, height * 0.95);
  final mid = (crown + headH * 0.5).round().clamp(0, height - 1);
  final cx = left[mid] < 0 ? width / 2 : (left[mid] + right[mid]) / 2;
  return HeadEstimate(centerX: cx, crownY: crown.toDouble(), chinY: crown + headH);
}

/// Transform that puts [head] on the guides of [spec]: top of head on the
/// top line, chin in the middle of the chin zone, centred.
EditTransform fitHead({required PhotoSpec spec, required int imageW, required int imageH, required HeadEstimate head}) {
  final base = coverScale(imageW, imageH, spec.aspect);
  final targetHead = spec.headMidMm / spec.widthMm; // frame units
  final scale = targetHead / (head.height * base);
  final k = base * scale;
  final crownF = spec.topGap / spec.widthMm;
  final fh = 1 / spec.aspect;
  return EditTransform(
    scale: scale,
    dx: -(head.centerX - imageW / 2) * k,
    dy: crownF - fh / 2 - (head.crownY - imageH / 2) * k,
  ).clamped();
}

// ── Tone ──────────────────────────────────────────────────────────────────

/// Brightness −0.3…0.3, contrast 0.7…1.3 (1 = unchanged).
int adjustChannel(int v, double brightness, double contrast) =>
    ((v - 128) * contrast + 128 + brightness * 255).round().clamp(0, 255);

Uint8List toneLut(double brightness, double contrast) =>
    Uint8List.fromList(List.generate(256, (v) => adjustChannel(v, brightness, contrast)));

/// The same adjustment as a 5×4 colour matrix (Flutter `ColorFilter.matrix`).
List<double> toneMatrix(double brightness, double contrast) {
  final o = 128 * (1 - contrast) + brightness * 255;
  return [contrast, 0, 0, 0, o, 0, contrast, 0, 0, o, 0, 0, contrast, 0, o, 0, 0, 0, 1, 0];
}

bool isNeutralTone(double brightness, double contrast) => brightness.abs() < 0.005 && (contrast - 1).abs() < 0.005;

// ── JPEG metadata ─────────────────────────────────────────────────────────

/// Writes [dpi] into the JFIF header (APP0 right after SOI), so printers and
/// editors know the physical size. Returns the input unchanged when the file
/// has no JFIF header.
Uint8List withJpegDpi(Uint8List jpeg, int dpi) {
  if (!_hasJfif(jpeg)) return jpeg;
  final out = Uint8List.fromList(jpeg);
  out[13] = 1; // dots per inch
  out[14] = (dpi >> 8) & 0xFF;
  out[15] = dpi & 0xFF;
  out[16] = (dpi >> 8) & 0xFF;
  out[17] = dpi & 0xFF;
  return out;
}

/// DPI stored in the JFIF header, or null.
int? jpegDpi(Uint8List jpeg) {
  if (!_hasJfif(jpeg) || jpeg[13] != 1) return null;
  return (jpeg[14] << 8) | jpeg[15];
}

bool _hasJfif(Uint8List b) =>
    b.length >= 18 &&
    b[0] == 0xFF &&
    b[1] == 0xD8 &&
    b[2] == 0xFF &&
    b[3] == 0xE0 &&
    b[6] == 0x4A && // J
    b[7] == 0x46 && // F
    b[8] == 0x49 && // I
    b[9] == 0x46 && // F
    b[10] == 0;

// ── Print sheets ──────────────────────────────────────────────────────────

enum SheetPaper {
  /// 4 × 6 in (10 × 15 cm) photo paper.
  photo4x6(101.6, 152.4, 3),
  a4(210, 297, 6);

  const SheetPaper(this.widthMm, this.heightMm, this.marginMm);

  /// Portrait size.
  final double widthMm, heightMm;

  /// Kept clear at the edges (printers and labs trim or skip them).
  final double marginMm;
}

/// Space between photos, room for cutting.
const sheetGapMm = 2.0;

class SheetCell {
  const SheetCell(this.x, this.y);

  /// Top-left corner in mm from the sheet's top-left.
  final double x, y;
}

class SheetLayout {
  const SheetLayout({
    required this.paper,
    required this.landscape,
    required this.sheetWidthMm,
    required this.sheetHeightMm,
    required this.photoWidthMm,
    required this.photoHeightMm,
    required this.cols,
    required this.rows,
    required this.cells,
  });

  final SheetPaper paper;
  final bool landscape;
  final double sheetWidthMm, sheetHeightMm;
  final double photoWidthMm, photoHeightMm;
  final int cols, rows;

  /// Where the photos go (the first [count] grid places, row by row).
  final List<SheetCell> cells;

  int get capacity => cols * rows;
  int get count => cells.length;
}

/// Grid of [photoW]×[photoH] mm photos on [paper], in whichever orientation
/// fits more, centred, with [gapMm] between photos and the paper's margin
/// kept clear. [count] limits the copies (null = fill the sheet).
SheetLayout layoutSheet(SheetPaper paper, double photoW, double photoH, {double gapMm = sheetGapMm, int? count}) {
  ({int cols, int rows}) fit(double sw, double sh) {
    final uw = sw - 2 * paper.marginMm, uh = sh - 2 * paper.marginMm;
    // Tiny tolerance so exact fits aren't lost to floating point.
    final cols = ((uw + gapMm + 1e-6) / (photoW + gapMm)).floor();
    final rows = ((uh + gapMm + 1e-6) / (photoH + gapMm)).floor();
    return (cols: math.max(0, cols), rows: math.max(0, rows));
  }

  final portrait = fit(paper.widthMm, paper.heightMm);
  final land = fit(paper.heightMm, paper.widthMm);
  final useLandscape = land.cols * land.rows > portrait.cols * portrait.rows;
  final g = useLandscape ? land : portrait;
  final sw = useLandscape ? paper.heightMm : paper.widthMm;
  final sh = useLandscape ? paper.widthMm : paper.heightMm;
  final capacity = g.cols * g.rows;
  final n = (count ?? capacity).clamp(0, capacity);
  final gridW = g.cols * photoW + math.max(0, g.cols - 1) * gapMm;
  final gridH = g.rows * photoH + math.max(0, g.rows - 1) * gapMm;
  final x0 = (sw - gridW) / 2, y0 = (sh - gridH) / 2;
  final cells = <SheetCell>[
    for (var i = 0; i < n; i++) SheetCell(x0 + (i % g.cols) * (photoW + gapMm), y0 + (i ~/ g.cols) * (photoH + gapMm)),
  ];
  return SheetLayout(
    paper: paper,
    landscape: useLandscape,
    sheetWidthMm: sw,
    sheetHeightMm: sh,
    photoWidthMm: photoW,
    photoHeightMm: photoH,
    cols: g.cols,
    rows: g.rows,
    cells: cells,
  );
}
