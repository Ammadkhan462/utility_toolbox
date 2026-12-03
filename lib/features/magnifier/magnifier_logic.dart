/// Pure logic for the Magnifier (no widgets; unit tested): reading filters,
/// camera zoom steps and pinch mapping, and the pan/zoom of a frozen picture.
library;

import 'dart:math' as math;
import 'dart:ui' show Color, Offset, Size;

// ── Reading filters ─────────────────────────────────────────────────────────

enum MagnifierFilter { normal, highContrast, inverted, blackOnYellow }

/// Contrast boost used by the high-contrast filters (around mid grey).
const double filterContrast = 2.2;

// Rec. 709 luminance weights.
const _lr = 0.2126, _lg = 0.7152, _lb = 0.0722;

/// 5×4 colour matrix for [ColorFilter.matrix] (offsets in 0..255), or null
/// for no filter.
List<double>? filterMatrix(MagnifierFilter f) {
  const c = filterContrast;
  // Grey level with contrast stretched around 128: c·L + 128·(1−c).
  const t = 128 * (1 - c);
  switch (f) {
    case MagnifierFilter.normal:
      return null;
    case MagnifierFilter.highContrast:
      return const [
        c * _lr, c * _lg, c * _lb, 0, t, //
        c * _lr, c * _lg, c * _lb, 0, t,
        c * _lr, c * _lg, c * _lb, 0, t,
        0, 0, 0, 1, 0,
      ];
    case MagnifierFilter.inverted:
      // 255 − (c·L + t): white text on black.
      return const [
        -c * _lr, -c * _lg, -c * _lb, 0, 255 - t, //
        -c * _lr, -c * _lg, -c * _lb, 0, 255 - t,
        -c * _lr, -c * _lg, -c * _lb, 0, 255 - t,
        0, 0, 0, 1, 0,
      ];
    case MagnifierFilter.blackOnYellow:
      // Light areas → yellow (255, 255, 0), dark areas → black.
      return const [
        c * _lr, c * _lg, c * _lb, 0, t, //
        c * _lr, c * _lg, c * _lb, 0, t,
        0, 0, 0, 0, 0,
        0, 0, 0, 1, 0,
      ];
  }
}

/// What [filterMatrix] does to one opaque colour (clamped like the GPU does).
/// Used for the filter swatches and in tests.
Color applyFilter(MagnifierFilter f, Color color) {
  final m = filterMatrix(f);
  if (m == null) return color;
  final r = color.r * 255, g = color.g * 255, b = color.b * 255, a = color.a * 255;
  int ch(int row) {
    final v = m[row * 5] * r + m[row * 5 + 1] * g + m[row * 5 + 2] * b + m[row * 5 + 3] * a + m[row * 5 + 4];
    return v.round().clamp(0, 255);
  }

  return Color.fromARGB(ch(3), ch(0), ch(1), ch(2));
}

// ── Camera zoom (CameraX linear zoom, 0 = widest, 1 = maximum) ─────────────

/// Zoom the magnifier opens with: already enlarged, still easy to aim.
const double defaultZoom = 0.35;

/// One tap on the − / + buttons.
const double zoomStep = 0.1;

double clampZoom(double z) => z.isNaN ? 0 : z.clamp(0.0, 1.0).toDouble();

/// Next zoom level for a − ([direction] < 0) or + button press, snapped to
/// the [zoomStep] grid so repeated taps land on round values.
double stepZoom(double zoom, int direction) {
  final steps = zoom / zoomStep;
  // Small tolerance so 0.3000001 counts as being on the 0.3 step.
  final next = direction > 0 ? (steps + 1e-6).floor() + 1 : (steps - 1e-6).ceil() - 1;
  return clampZoom(next * zoomStep);
}

/// Camera zoom for a two-finger pinch that started at [startZoom]. Spreading
/// the fingers to twice their distance adds 0.3.
double pinchZoom(double startZoom, double gestureScale) {
  if (gestureScale <= 0 || gestureScale.isNaN) return clampZoom(startZoom);
  return clampZoom(startZoom + math.log(gestureScale) / math.ln2 * 0.3);
}

/// 0..100 for display.
int zoomPercent(double zoom) => (clampZoom(zoom) * 100).round();

// ── Frozen picture: digital pan & zoom ─────────────────────────────────────

/// Scale and translation of the frozen picture inside the viewport
/// (translate, then scale, about the top-left corner).
class ViewTransform {
  const ViewTransform({this.scale = 1, this.offset = Offset.zero});

  static const identity = ViewTransform();
  static const double maxScale = 5;

  final double scale;
  final Offset offset;

  bool get isIdentity => scale == 1 && offset == Offset.zero;

  /// State for a gesture that began in [start] with fingers at [startFocal],
  /// now at [focal] and spread by [gestureScale]. The picture point that was
  /// under the fingers stays under them, and the picture always covers the
  /// viewport (no empty edges).
  static ViewTransform fromGesture({
    required ViewTransform start,
    required Offset startFocal,
    required Offset focal,
    required double gestureScale,
    required Size viewport,
  }) {
    final s = (start.scale * (gestureScale.isNaN || gestureScale <= 0 ? 1 : gestureScale))
        .clamp(1.0, maxScale)
        .toDouble();
    final anchor = (startFocal - start.offset) / start.scale; // picture coords
    return ViewTransform(scale: s, offset: clampOffset(focal - anchor * s, s, viewport));
  }

  /// Keeps a picture scaled by [scale] covering the whole [viewport].
  static Offset clampOffset(Offset o, double scale, Size viewport) {
    final minX = viewport.width - viewport.width * scale;
    final minY = viewport.height - viewport.height * scale;
    return Offset(o.dx.clamp(math.min(minX, 0), 0).toDouble(), o.dy.clamp(math.min(minY, 0), 0).toDouble());
  }

  /// Where a picture point ends up on screen.
  Offset apply(Offset p) => offset + p * scale;
}
