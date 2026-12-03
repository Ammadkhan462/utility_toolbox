/// Pure helpers for the PDF Reader: page layout, render resolution, colour
/// themes, search-hit geometry and read-aloud text. No Flutter widgets and
/// no I/O, so everything here is unit tested.
library;

import 'dart:math' as math;
import 'dart:ui';

// ── Page geometry ─────────────────────────────────────────────────────────

/// One page as stored in the PDF: unrotated size in points plus `/Rotate`
/// as clockwise quarter turns.
class ReaderPageGeom {
  const ReaderPageGeom(this.width, this.height, [this.quarterTurns = 0]);

  final double width;
  final double height;
  final int quarterTurns;

  /// The page as a viewer shows it (rotation applied), in points.
  Size get visualSize => quarterTurns.isOdd ? Size(height, width) : Size(width, height);

  /// Width / height as displayed; falls back to A4 for broken sizes.
  double get aspect {
    final v = visualSize;
    if (!(v.width > 0) || !(v.height > 0)) return 1 / math.sqrt2;
    return (v.width / v.height).clamp(0.05, 20.0);
  }
}

/// Where every page sits in the continuous vertical strip, in logical
/// pixels at zoom 1 (page width = viewport width minus side padding).
class ReaderLayout {
  ReaderLayout._(this.tops, this.heights, this.pageWidth, this.sidePadding, this.totalHeight);

  /// Lays out [aspects] (width / height per page) for a viewport [width].
  factory ReaderLayout.compute(
    List<double> aspects,
    double width, {
    double gap = 10,
    double sidePadding = 8,
  }) {
    final pageWidth = math.max(1.0, width - 2 * sidePadding);
    final tops = <double>[];
    final heights = <double>[];
    var y = gap;
    for (final a in aspects) {
      final h = pageWidth / (a > 0 ? a : 1 / math.sqrt2);
      tops.add(y);
      heights.add(h);
      y += h + gap;
    }
    return ReaderLayout._(tops, heights, pageWidth, sidePadding, y);
  }

  final List<double> tops;
  final List<double> heights;
  final double pageWidth;
  final double sidePadding;
  final double totalHeight;

  int get pageCount => tops.length;

  Rect pageRect(int page) => Rect.fromLTWH(sidePadding, tops[page], pageWidth, heights[page]);

  /// The page under strip coordinate [y] (gaps belong to the page above).
  int pageAt(double y) {
    if (tops.isEmpty) return 0;
    var lo = 0;
    var hi = tops.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (tops[mid] <= y) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// First and last page that intersect [top, bottom].
  (int, int) visibleRange(double top, double bottom) {
    if (tops.isEmpty) return (0, -1);
    return (pageAt(top), pageAt(math.max(top, bottom)));
  }

  /// The page the reader is "on": the one covering the middle of the
  /// viewport, except at the very top/bottom of the document.
  int currentPage(double top, double viewportHeight) {
    if (tops.isEmpty) return 0;
    if (top <= 1) return 0;
    if (top + viewportHeight >= totalHeight - 1) return tops.length - 1;
    return pageAt(top + viewportHeight / 2);
  }
}

/// Pages to keep rendered around the visible range, nearest first.
List<int> pagesToRender(int first, int last, int pageCount, {int margin = 2}) {
  if (pageCount <= 0 || last < first) return const [];
  final result = <int>[];
  for (var p = first; p <= last; p++) {
    if (p >= 0 && p < pageCount) result.add(p);
  }
  for (var d = 1; d <= margin; d++) {
    if (last + d < pageCount) result.add(last + d);
    if (first - d >= 0) result.add(first - d);
  }
  return result;
}

// ── Render resolution ─────────────────────────────────────────────────────

/// Zoom tiers that get their own bitmap. Re-rendering only when crossing a
/// tier keeps pinch-zooming smooth.
const readerZoomTiers = [1.0, 2.0, 3.5];

int zoomTierFor(double scale) {
  if (scale < 1.45) return 0;
  if (scale < 2.6) return 1;
  return 2;
}

/// Target bitmap width in physical pixels for one page at [tier].
///
/// The base width matches the screen (capped so low-end phones with odd
/// densities don't allocate huge bitmaps); zoom tiers multiply it, then a
/// pixel budget keeps one page under [maxPixels] whatever its shape.
int targetBitmapWidth({
  required double pageWidthLogical,
  required double devicePixelRatio,
  required double aspect,
  required int tier,
  int maxBaseWidth = 1440,
  int maxPixels = 6000000,
}) {
  final base = math.min(pageWidthLogical * devicePixelRatio, maxBaseWidth.toDouble());
  var width = base * readerZoomTiers[tier.clamp(0, readerZoomTiers.length - 1)];
  final a = aspect > 0 ? aspect : 1 / math.sqrt2;
  // width * (width / a) <= maxPixels
  final maxWidth = math.sqrt(maxPixels * a);
  width = math.min(width, maxWidth);
  return math.max(64, width.floor());
}

/// DPI that makes a page [pageWidthPoints] wide come out [targetWidthPx]
/// pixels wide.
double dpiForWidth(double pageWidthPoints, int targetWidthPx) {
  if (!(pageWidthPoints > 0)) return 96;
  return (targetWidthPx / pageWidthPoints * 72).clamp(18.0, 1200.0);
}

// ── Page colours ──────────────────────────────────────────────────────────

enum ReaderTheme { day, sepia, night }

/// Colour matrix applied to rendered pages, or null for plain day mode.
/// Each channel maps linearly so paper → background and ink → text colour
/// while colours in photos and charts stay recognisable.
List<double>? readerColorMatrix(ReaderTheme theme) {
  switch (theme) {
    case ReaderTheme.day:
      return null;
    case ReaderTheme.sepia:
      // white → #F4ECD8, black → #5B4636
      return _linearMap(const [0x5B, 0x46, 0x36], const [0xF4, 0xEC, 0xD8]);
    case ReaderTheme.night:
      // white → #1B1C22, black → #D6D6DC (inverted, softened)
      return _linearMap(const [0xD6, 0xD6, 0xDC], const [0x1B, 0x1C, 0x22]);
  }
}

/// Maps channel value 0 → [dark] and 255 → [light] for each of R, G, B.
List<double> _linearMap(List<int> dark, List<int> light) {
  double scale(int c) => (light[c] - dark[c]) / 255.0;
  return [
    scale(0), 0, 0, 0, dark[0].toDouble(),
    0, scale(1), 0, 0, dark[1].toDouble(),
    0, 0, scale(2), 0, dark[2].toDouble(),
    0, 0, 0, 1, 0,
  ];
}

/// The paper colour behind a page for [theme] (what white maps to).
Color readerPaperColor(ReaderTheme theme) => switch (theme) {
  ReaderTheme.day => const Color(0xFFFFFFFF),
  ReaderTheme.sepia => const Color(0xFFF4ECD8),
  ReaderTheme.night => const Color(0xFF1B1C22),
};

// ── Search hits ───────────────────────────────────────────────────────────

/// One search match: page and its box as 0..1 fractions of the page as
/// displayed.
class SearchHit {
  const SearchHit(this.page, this.rect);

  final int page;
  final Rect rect;

  @override
  bool operator ==(Object other) => other is SearchHit && other.page == page && other.rect == rect;

  @override
  int get hashCode => Object.hash(page, rect);
}

/// Turns a match box in page points into page fractions, with a little
/// padding so the highlight doesn't clip the glyphs. Returns null for
/// boxes that are empty or entirely off the page.
Rect? normalizeHitRect(Rect points, Size pageSize) {
  if (!(pageSize.width > 0) || !(pageSize.height > 0)) return null;
  if (!(points.width > 0) || !(points.height > 0)) return null;
  const pad = 1.5;
  final r = Rect.fromLTRB(
    (points.left - pad) / pageSize.width,
    (points.top - pad) / pageSize.height,
    (points.right + pad) / pageSize.width,
    (points.bottom + pad) / pageSize.height,
  );
  final clipped = r.intersect(const Rect.fromLTRB(0, 0, 1, 1));
  if (clipped.width <= 0 || clipped.height <= 0) return null;
  return clipped;
}

/// Sorts hits in reading order: by page, then top to bottom, then left to
/// right (boxes on the same line compare by x).
List<SearchHit> sortHits(Iterable<SearchHit> hits) {
  final list = hits.toList();
  list.sort((a, b) {
    if (a.page != b.page) return a.page.compareTo(b.page);
    if ((a.rect.top - b.rect.top).abs() > 0.004) return a.rect.top.compareTo(b.rect.top);
    return a.rect.left.compareTo(b.rect.left);
  });
  return list;
}

/// The hit to show first: the first one on or after [currentPage], else
/// the very first. -1 when there are none.
int firstHitFrom(List<SearchHit> hits, int currentPage) {
  if (hits.isEmpty) return -1;
  final i = hits.indexWhere((h) => h.page >= currentPage);
  return i < 0 ? 0 : i;
}

/// Lower-case, single-spaced text used to decide quickly whether a page can
/// contain [query] at all before asking the (slow) exact search.
String normalizeForSearch(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

// ── Read aloud ────────────────────────────────────────────────────────────

/// Cleans extracted page text for speech: joins hyphenated line breaks and
/// lines broken mid-sentence, and collapses whitespace.
String textForSpeech(String raw) {
  var t = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  t = t.replaceAll(RegExp(r'-\n(?=\p{Ll})', unicode: true), '');
  t = t.replaceAll(RegExp(r'\n{2,}'), ' ');
  t = t.replaceAll(RegExp(r'[ \t]*\n[ \t]*'), ' ');
  t = t.replaceAll(' ', '\n');
  t = t.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
  return t.trim();
}

/// Splits [text] into pieces no longer than [maxLength] (Android's TTS
/// rejects inputs over ~4000 chars), preferring paragraph, then sentence,
/// then word boundaries.
List<String> chunkForSpeech(String text, {int maxLength = 3000}) {
  final chunks = <String>[];
  var rest = text.trim();
  while (rest.isNotEmpty) {
    if (rest.length <= maxLength) {
      chunks.add(rest);
      break;
    }
    final window = rest.substring(0, maxLength);
    var cut = window.lastIndexOf('\n');
    if (cut < maxLength ~/ 3) {
      cut = _lastSentenceEnd(window);
    }
    if (cut < maxLength ~/ 3) cut = window.lastIndexOf(' ');
    if (cut <= 0) cut = maxLength;
    final piece = rest.substring(0, cut).trim();
    if (piece.isNotEmpty) chunks.add(piece);
    rest = rest.substring(cut).trim();
  }
  return chunks;
}

int _lastSentenceEnd(String s) {
  var best = -1;
  for (final m in RegExp(r'[.!?।۔؟。]+[\s"”’)]').allMatches(s)) {
    best = m.end;
  }
  return best;
}

/// Picks a speech language for [text] from its script, falling back to the
/// app language. Arabic script means Urdu for Urdu users, otherwise Arabic.
String guessSpeechLanguage(String text, String appLanguage) {
  var arabic = 0, devanagari = 0, bengali = 0, cyrillic = 0, latin = 0;
  var seen = 0;
  for (final rune in text.runes) {
    if (seen > 600) break;
    if (rune >= 0x0600 && rune <= 0x06FF || rune >= 0x0750 && rune <= 0x077F) {
      arabic++;
    } else if (rune >= 0x0900 && rune <= 0x097F) {
      devanagari++;
    } else if (rune >= 0x0980 && rune <= 0x09FF) {
      bengali++;
    } else if (rune >= 0x0400 && rune <= 0x04FF) {
      cyrillic++;
    } else if (rune >= 0x41 && rune <= 0x5A || rune >= 0x61 && rune <= 0x7A || rune >= 0xC0 && rune <= 0x24F) {
      latin++;
    } else {
      continue;
    }
    seen++;
  }
  if (seen == 0) return appLanguage;
  final counts = {'arabic': arabic, 'hi': devanagari, 'bn': bengali, 'ru': cyrillic, 'latin': latin};
  final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  switch (top) {
    case 'arabic':
      return appLanguage == 'ur' ? 'ur' : 'ar';
    case 'latin':
      // English documents are by far the most common: recognise them by
      // their little words. Other Latin text is read in the app language
      // when that is a Latin-script language.
      if (_looksEnglish(text)) return 'en';
      const latinLanguages = {'en', 'de', 'es', 'fr', 'id', 'pt', 'tr'};
      return latinLanguages.contains(appLanguage) ? appLanguage : 'en';
    default:
      return top;
  }
}

const _englishWords = {'the', 'and', 'of', 'to', 'is', 'in', 'for', 'that', 'with', 'are', 'this', 'you'};

bool _looksEnglish(String text) {
  final words = RegExp(r'[A-Za-z]+').allMatches(text).take(300).map((m) => m.group(0)!.toLowerCase()).toList();
  if (words.length < 5) return false;
  final hits = words.where(_englishWords.contains).length;
  return hits / words.length >= 0.08;
}
