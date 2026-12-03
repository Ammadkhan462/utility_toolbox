/// The "hit an exact file size" search shared by photos and PDFs.
///
/// It only knows about a `scale` (1.0 = full size) and a JPEG `quality`;
/// the caller's [AttemptFn] does the real encoding and reports the size.
/// Pure Dart, so it runs inside isolates and is unit tested with synthetic
/// images.
library;

import 'dart:math' as math;

/// One encode: the result of [scale] × [quality], [size] bytes.
class SearchAttempt<T> {
  const SearchAttempt({required this.scale, required this.quality, required this.size, required this.payload});

  final double scale;
  final int quality;
  final int size;

  /// Whatever the encoder produced (JPEG bytes, a size estimate, ...).
  final T payload;
}

typedef AttemptFn<T> = Future<SearchAttempt<T>> Function(double scale, int quality);

class SearchResult<T> {
  const SearchResult({required this.best, required this.fits, required this.attempts});

  /// The largest attempt that fits, or — when nothing fits — the smallest
  /// one we could make (that is the honest "minimum achievable").
  final SearchAttempt<T> best;
  final bool fits;

  /// Number of encodes it took.
  final int attempts;
}

/// Thrown from [searchToTarget] when [CancelToken.cancel] was called.
class SearchCancelled implements Exception {
  const SearchCancelled();
}

class CancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;

  void throwIfCancelled() {
    if (_cancelled) throw const SearchCancelled();
  }
}

/// Settings for [searchToTarget].
class SearchSpec {
  const SearchSpec({
    required this.targetBytes,
    this.maxQuality = 95,
    this.goodQuality = 50,
    this.minQuality = 10,
    this.minScale = 1.0,
    this.allowDownscale = true,
    this.maxRounds = 10,
    this.lowerBound = 0.9,
  });

  final int targetBytes;

  /// Best quality tried first.
  final int maxQuality;

  /// While shrinking is still possible we don't go below this quality:
  /// fewer pixels look better than blocky JPEG artefacts.
  final int goodQuality;

  /// Lowest quality tried at the smallest allowed size.
  final int minQuality;

  /// Smallest scale allowed (e.g. 100 px shortest side / current side).
  final double minScale;

  /// False when the pixel size is fixed (exact dimensions requested).
  final bool allowDownscale;

  final int maxRounds;

  /// We aim for a result between `lowerBound × target` and the target:
  /// portals reject files that are too big, and a much smaller one wastes
  /// quality.
  final double lowerBound;
}

/// Finds the best-looking result no bigger than [SearchSpec.targetBytes].
///
/// 1. At the current size, try the best quality. Fits → done.
/// 2. Try [SearchSpec.goodQuality]. Too big → shrink by about
///    √(target / size) with a safety margin and go back to 1.
/// 3. Otherwise binary-search the highest quality that fits.
/// 4. At the smallest allowed size the quality may drop to
///    [SearchSpec.minQuality]; if even that is too big, the smallest attempt
///    is returned with `fits == false`.
///
/// Never upscales: scale stays ≤ 1.
Future<SearchResult<T>> searchToTarget<T>(
  SearchSpec spec,
  AttemptFn<T> attempt, {
  CancelToken? cancel,
  void Function(SearchAttempt<T> attempt)? onAttempt,
}) async {
  final target = spec.targetBytes;
  final minScale = spec.allowDownscale ? spec.minScale.clamp(0.0, 1.0) : 1.0;
  var count = 0;
  SearchAttempt<T>? smallest;

  Future<SearchAttempt<T>> run(double scale, int q) async {
    cancel?.throwIfCancelled();
    final a = await attempt(scale, q);
    count++;
    onAttempt?.call(a);
    if (smallest == null || a.size < smallest!.size) smallest = a;
    return a;
  }

  SearchResult<T> done(SearchAttempt<T> best, {bool fits = true}) =>
      SearchResult(best: best, fits: fits, attempts: count);

  var scale = 1.0;
  for (var round = 0; round < spec.maxRounds; round++) {
    // Last round: go straight to the smallest allowed size.
    if (round == spec.maxRounds - 1) scale = minScale;
    final atFloor = !spec.allowDownscale || scale <= minScale + 1e-9;
    final lowQ = atFloor ? spec.minQuality : spec.goodQuality;

    final top = await run(scale, spec.maxQuality);
    if (top.size <= target) return done(top);

    final low = await run(scale, lowQ);
    if (low.size > target) {
      if (atFloor) return done(smallest!, fits: false);
      // Shrink so that [lowQ] lands a little under the target.
      final f = math.sqrt(target / low.size) * 0.95;
      scale = math.max(minScale, scale * math.min(f, 0.9));
      continue;
    }

    // low fits, top doesn't: highest fitting quality in (lowQ, maxQ).
    var best = low;
    var firstTooBig = top; // lowest quality seen that was too big
    var lo = lowQ + 1, hi = spec.maxQuality - 1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      final a = await run(scale, mid);
      if (a.size <= target) {
        best = a;
        lo = mid + 1;
      } else {
        if (mid < firstTooBig.quality) firstTooBig = a;
        hi = mid - 1;
      }
    }

    // Quality steps can jump past the [lowerBound, 1] window. Try the next
    // quality up at a slightly smaller size to land closer to the target.
    if (best.size < target * spec.lowerBound && spec.allowDownscale) {
      final s = scale * math.sqrt(target * 0.97 / firstTooBig.size);
      if (s >= minScale && s < scale) {
        final a = await run(s, firstTooBig.quality);
        if (a.size <= target && a.size > best.size) best = a;
      }
    }
    return done(best);
  }
  // Ran out of rounds (should not happen with sane encoders).
  final s = smallest!;
  return done(s, fits: s.size <= target);
}

/// Scale that brings a [shortSide] px image down to [minShortSide] px
/// (1.0 when it is already that small).
double minScaleFor(int shortSide, {int minShortSide = 100}) =>
    shortSide <= minShortSide ? 1.0 : minShortSide / shortSide;

/// Pixel size for [scale] of a [width]×[height] image (at least 1×1).
({int width, int height}) scaledSize(int width, int height, double scale) {
  if (scale >= 1) return (width: width, height: height);
  return (width: math.max(1, (width * scale).round()), height: math.max(1, (height * scale).round()));
}
