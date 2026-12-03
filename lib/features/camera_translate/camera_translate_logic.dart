// Pure logic for Camera Translate: geometry, colour sampling, text fitting,
// block grouping / reading order and language ↔ script mapping. Nothing in
// here touches ML Kit or widgets, so it is unit-tested directly
// (test/camera_translate_logic_test.dart).

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

// ─────────────────────────────────────────────────────────────────────────────
//  Geometry
// ─────────────────────────────────────────────────────────────────────────────

/// A possibly rotated rectangle in image pixels: [center], size along its
/// own axes, and [angle] in radians (clockwise, as on screen).
class TextQuad {
  const TextQuad({
    required this.center,
    required this.width,
    required this.height,
    this.angle = 0,
  });

  factory TextQuad.fromRect(Rect r) =>
      TextQuad(center: r.center, width: r.width, height: r.height);

  /// From ML Kit's four corner points (top-left, top-right, bottom-right,
  /// bottom-left in reading direction). Falls back to [fallback] when the
  /// points are missing or degenerate.
  factory TextQuad.fromCorners(List<Offset> c, Rect fallback) {
    if (c.length != 4) return TextQuad.fromRect(fallback);
    final top = c[1] - c[0];
    final bottom = c[2] - c[3];
    final left = c[3] - c[0];
    final right = c[2] - c[1];
    final w = (top.distance + bottom.distance) / 2;
    final h = (left.distance + right.distance) / 2;
    if (w < 1 || h < 1 || !w.isFinite || !h.isFinite) {
      return TextQuad.fromRect(fallback);
    }
    var angle = math.atan2(top.dy + bottom.dy, top.dx + bottom.dx);
    if (angle.abs() < 0.005) angle = 0;
    final center = Offset(
      (c[0].dx + c[1].dx + c[2].dx + c[3].dx) / 4,
      (c[0].dy + c[1].dy + c[2].dy + c[3].dy) / 4,
    );
    return TextQuad(center: center, width: w, height: h, angle: angle);
  }

  final Offset center;
  final double width;
  final double height;
  final double angle;

  bool get isRotated => angle != 0;

  /// Corners in drawing order: top-left, top-right, bottom-right, bottom-left.
  List<Offset> get corners {
    final cos = math.cos(angle), sin = math.sin(angle);
    Offset rot(double x, double y) =>
        center + Offset(x * cos - y * sin, x * sin + y * cos);
    final hw = width / 2, hh = height / 2;
    return [rot(-hw, -hh), rot(hw, -hh), rot(hw, hh), rot(-hw, hh)];
  }

  /// Axis-aligned bounds.
  Rect get bounds {
    if (!isRotated) {
      return Rect.fromCenter(center: center, width: width, height: height);
    }
    final pts = corners;
    var l = pts.first.dx, r = l, t = pts.first.dy, b = t;
    for (final p in pts) {
      l = math.min(l, p.dx);
      r = math.max(r, p.dx);
      t = math.min(t, p.dy);
      b = math.max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Whether [p] lies inside (hit testing a tap in image pixels).
  bool contains(Offset p, {double slop = 0}) {
    final d = p - center;
    final cos = math.cos(-angle), sin = math.sin(-angle);
    final x = d.dx * cos - d.dy * sin;
    final y = d.dx * sin + d.dy * cos;
    return x.abs() <= width / 2 + slop && y.abs() <= height / 2 + slop;
  }

  TextQuad inflate(double dx, double dy) => TextQuad(
    center: center,
    width: width + dx * 2,
    height: height + dy * 2,
    angle: angle,
  );

  /// Same quad grown (or shrunk) to [newHeight], keeping its top edge and
  /// then nudged so its bounds stay inside [image] where possible.
  TextQuad growTo(double newHeight, Size image) {
    final extra = newHeight - height;
    final cos = math.cos(angle), sin = math.sin(angle);
    // Move the centre down along the quad's own y axis by half the growth.
    var c = center + Offset(-sin * extra / 2, cos * extra / 2);
    var q = TextQuad(center: c, width: width, height: newHeight, angle: angle);
    final b = q.bounds;
    var dx = 0.0, dy = 0.0;
    if (b.bottom > image.height) dy = image.height - b.bottom;
    if (b.top + dy < 0) dy = -b.top;
    if (b.right > image.width) dx = image.width - b.right;
    if (b.left + dx < 0) dx = -b.left;
    if (dx != 0 || dy != 0) {
      c = c + Offset(dx, dy);
      q = TextQuad(center: c, width: width, height: newHeight, angle: angle);
    }
    return q;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Colour sampling and contrast
// ─────────────────────────────────────────────────────────────────────────────

/// Background colour behind a block of text: the average colour of pixels
/// on a thin ring just outside [quad], ignoring the darkest and brightest
/// fifth (stray glyph strokes, glare). [rgba] is tightly packed RGBA8888.
/// Returns opaque ARGB, or null when the ring is entirely off the image.
int? sampleBorderColor(
  Uint8List rgba,
  int width,
  int height,
  TextQuad quad, {
  double margin = 2,
  int maxSamples = 320,
}) {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return null;
  }
  final ring = quad.inflate(margin, margin).corners;
  var perimeter = 0.0;
  for (var i = 0; i < 4; i++) {
    perimeter += (ring[(i + 1) % 4] - ring[i]).distance;
  }
  if (perimeter <= 0) return null;
  final step = math.max(1.0, perimeter / maxSamples);

  final samples = <int>[]; // packed 0xLLRRGGBB-ish: lum << 24 | rgb
  for (var i = 0; i < 4; i++) {
    final a = ring[i], b = ring[(i + 1) % 4];
    final len = (b - a).distance;
    final n = math.max(1, (len / step).floor());
    for (var k = 0; k < n; k++) {
      final p = Offset.lerp(a, b, k / n)!;
      final x = p.dx.round(), y = p.dy.round();
      if (x < 0 || y < 0 || x >= width || y >= height) continue;
      final o = (y * width + x) * 4;
      final r = rgba[o], g = rgba[o + 1], bl = rgba[o + 2];
      final lum = (r * 299 + g * 587 + bl * 114) ~/ 1000;
      samples.add((lum << 24) | (r << 16) | (g << 8) | bl);
    }
  }
  if (samples.isEmpty) return null;
  samples.sort();
  final trim = samples.length >= 5 ? (samples.length * 0.2).floor() : 0;
  var r = 0, g = 0, b = 0, n = 0;
  for (var i = trim; i < samples.length - trim; i++) {
    final s = samples[i];
    r += (s >> 16) & 0xFF;
    g += (s >> 8) & 0xFF;
    b += s & 0xFF;
    n++;
  }
  return 0xFF000000 | ((r ~/ n) << 16) | ((g ~/ n) << 8) | (b ~/ n);
}

/// WCAG relative luminance (0 = black, 1 = white) of an ARGB colour.
double relativeLuminance(int argb) {
  double ch(int v) {
    final c = v / 255;
    return c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * ch((argb >> 16) & 0xFF) +
      0.7152 * ch((argb >> 8) & 0xFF) +
      0.0722 * ch(argb & 0xFF);
}

/// WCAG contrast ratio between two colours (1–21).
double contrastRatio(int a, int b) {
  final la = relativeLuminance(a), lb = relativeLuminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

// Pure black: with any lighter "near black" some mid greys fall below 4.5:1.
const textDark = 0xFF000000;
const textLight = 0xFFFFFFFF;

/// Black or white, whichever reads better on [backgroundArgb].
int contrastingTextColor(int backgroundArgb) =>
    contrastRatio(backgroundArgb, textDark) >= contrastRatio(backgroundArgb, textLight)
        ? textDark
        : textLight;

// ─────────────────────────────────────────────────────────────────────────────
//  Text fitting
// ─────────────────────────────────────────────────────────────────────────────

/// Largest font size in [minSize]..[maxSize] for which [fits] is true
/// (binary search; [fits] must be monotonic). Returns [minSize] when even
/// that doesn't fit — the caller then grows the box.
double fitFontSize({
  required double minSize,
  required double maxSize,
  required bool Function(double size) fits,
  double precision = 0.5,
}) {
  if (maxSize <= minSize) return minSize;
  if (fits(maxSize)) return maxSize;
  if (!fits(minSize)) return minSize;
  var lo = minSize, hi = maxSize;
  while (hi - lo > precision) {
    final mid = (lo + hi) / 2;
    if (fits(mid)) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Rough font size at which [chars] characters fill [box]: average glyph
/// width [charWidthEm] and line height [lineHeightEm] (in ems). Used to
/// narrow the measured search; never larger than one line filling the box.
double estimateFontSize(
  Size box,
  int chars, {
  double charWidthEm = 0.55,
  double lineHeightEm = 1.2,
}) {
  if (box.width <= 0 || box.height <= 0) return 0;
  final n = math.max(1, chars);
  final byArea = math.sqrt(box.width * box.height / (n * charWidthEm * lineHeightEm));
  return math.min(byArea, box.height / lineHeightEm);
}

/// Font size the original text was printed at (roughly): a line's box is
/// about 1.15 × the font size. Translations never get bigger than this.
double maxFontSizeFor(TextQuad quad, int lineCount) =>
    quad.height / math.max(1, lineCount) * 0.85;

/// Smallest font worth drawing on a photo of this size (image pixels).
double minFontSizeFor(int imageWidth, int imageHeight) =>
    math.max(8.0, math.min(imageWidth, imageHeight) * 0.010);

// ─────────────────────────────────────────────────────────────────────────────
//  Blocks, lines and reading order
// ─────────────────────────────────────────────────────────────────────────────

class OcrLineData {
  const OcrLineData({
    required this.text,
    required this.quad,
    this.language,
    this.confidence,
  });

  final String text;
  final TextQuad quad;
  final String? language;
  final double? confidence;
}

class OcrBlockData {
  const OcrBlockData({
    required this.lines,
    required this.quad,
    this.language,
  });

  final List<OcrLineData> lines;
  final TextQuad quad;
  final String? language;

  String get text => lines.map((l) => l.text).join('\n');
}

/// One piece of text that is translated and drawn as one box: a whole
/// paragraph, or a single line of a list (menus, price lists).
class TextUnit {
  const TextUnit({
    required this.text,
    required this.quad,
    required this.lineCount,
    this.language,
  });

  final String text;
  final TextQuad quad;
  final int lineCount;

  /// Language ML Kit reported for it (raw code, may be null or "und").
  final String? language;
}

final _bullet = RegExp(r'^\s*(?:[•·▪●◦\-–—*]|\d{1,2}[.)])\s');

/// True when a multi-line block is a list of separate items (a menu, a
/// list of rooms on a sign) rather than one wrapped paragraph — the lines
/// are then translated on their own instead of being run together.
bool looksLikeList(List<OcrLineData> lines) {
  if (lines.length < 2) return false;
  if (lines.where((l) => _bullet.hasMatch(l.text)).length >= 2) return true;
  if (lines.length < 3) return false;

  final widths = lines.map((l) => l.quad.width).toList();
  final maxW = widths.reduce(math.max);
  final avgH = lines.map((l) => l.quad.height).reduce((a, b) => a + b) / lines.length;

  // Wrapped paragraphs fill (almost) every line but the last.
  var ragged = false;
  for (var i = 0; i < lines.length - 1; i++) {
    if (widths[i] < maxW * 0.6) ragged = true;
  }
  if (!ragged) return false;

  // Lists are left-aligned; centred signs ("NO / PARKING / ZONE") are not.
  final lefts = lines.map((l) => l.quad.bounds.left).toList();
  final leftAligned = lefts.every((x) => (x - lefts.first).abs() < avgH * 0.6);
  if (!leftAligned) return false;

  // Each item starts like a new entry: upper case, a digit, or a script
  // without case. A lower-case start means a wrapped sentence.
  final startsFresh = lines.every((l) {
    final t = l.text.trimLeft();
    if (t.isEmpty) return true;
    final first = t[0];
    return first.toUpperCase() == first;
  });
  return startsFresh;
}

final _letter = RegExp(r'\p{L}', unicode: true);
final _lowerStart = RegExp(r'^\p{Ll}', unicode: true);

/// Joins the lines of a wrapped paragraph: re-joins words hyphenated across
/// lines, and adds no spaces for Chinese / Japanese.
String joinLines(List<String> lines, {bool noSpaces = false}) {
  final out = StringBuffer();
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    if (out.isEmpty) {
      out.write(line);
      continue;
    }
    final current = out.toString();
    if (current.endsWith('-') &&
        current.length > 1 &&
        _letter.hasMatch(current[current.length - 2]) &&
        _lowerStart.hasMatch(line)) {
      out
        ..clear()
        ..write(current.substring(0, current.length - 1))
        ..write(line);
    } else {
      out
        ..write(noSpaces ? '' : ' ')
        ..write(line);
    }
  }
  return out.toString();
}

/// Indices of [boxes] in reading order: rows top to bottom (boxes whose
/// vertical centres overlap share a row), then left to right in a row
/// (right to left when [rtl]).
List<int> readingOrder(List<Rect> boxes, {bool rtl = false}) {
  final idx = List<int>.generate(boxes.length, (i) => i)
    ..sort((a, b) => boxes[a].top.compareTo(boxes[b].top));
  final rows = <List<int>>[];
  for (final i in idx) {
    final c = boxes[i].center.dy;
    List<int>? row;
    for (final r in rows) {
      final first = boxes[r.first];
      if (c >= first.top && c <= first.bottom) {
        row = r;
        break;
      }
    }
    if (row == null) {
      rows.add([i]);
    } else {
      row.add(i);
    }
  }
  for (final r in rows) {
    r.sort((a, b) => rtl
        ? boxes[b].right.compareTo(boxes[a].right)
        : boxes[a].left.compareTo(boxes[b].left));
  }
  return [for (final r in rows) ...r];
}

/// Splits OCR blocks into [TextUnit]s (paragraph → one unit, list → one
/// unit per line) and returns them in reading order.
List<TextUnit> buildUnits(List<OcrBlockData> blocks) {
  final units = <TextUnit>[];
  for (final b in blocks) {
    final lines = b.lines.where((l) => l.text.trim().isNotEmpty).toList();
    if (lines.isEmpty) continue;
    if (lines.length == 1) {
      final l = lines.first;
      units.add(TextUnit(
        text: l.text.trim(),
        quad: l.quad,
        lineCount: 1,
        language: l.language ?? b.language,
      ));
    } else if (looksLikeList(lines)) {
      for (final l in lines) {
        units.add(TextUnit(
          text: l.text.trim(),
          quad: l.quad,
          lineCount: 1,
          language: l.language ?? b.language,
        ));
      }
    } else {
      final texts = lines.map((l) => l.text).toList();
      final script = dominantTextScript(texts.join());
      final noSpaces = script == TextScript.han || script == TextScript.kana;
      units.add(TextUnit(
        text: joinLines(texts, noSpaces: noSpaces),
        quad: b.quad,
        lineCount: lines.length,
        language: b.language,
      ));
    }
  }
  final order = readingOrder(units.map((u) => u.quad.bounds).toList());
  return [for (final i in order) units[i]];
}

/// Whether the text has words worth translating (not just prices, phone
/// numbers or symbols). A single Chinese/Japanese/Korean character counts.
bool needsTranslation(String text) {
  var letters = 0;
  for (final m in _letter.allMatches(text)) {
    final cp = m.group(0)!.runes.first;
    if (_isCjk(cp) || _isHangul(cp)) return true;
    letters++;
    if (letters >= 2) return true;
  }
  return false;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Languages and scripts
// ─────────────────────────────────────────────────────────────────────────────

/// Writing systems the on-device text recognizer can read.
enum OcrScript { latin, devanagari, chinese, japanese, korean }

/// Translation languages written in the Latin alphabet (ML Kit codes).
const latinLanguages = {
  'af', 'sq', 'ca', 'hr', 'cs', 'da', 'nl', 'en', 'eo', 'et', 'fi', 'fr', //
  'gl', 'de', 'ht', 'hu', 'is', 'id', 'ga', 'it', 'lv', 'lt', 'ms', 'mt',
  'no', 'pl', 'pt', 'ro', 'sk', 'sl', 'es', 'sw', 'sv', 'tl', 'tr', 'vi',
  'cy',
};

/// The recognizer script for a source language, or null when text in that
/// language can't be read from a photo (Arabic, Urdu, Bengali, Cyrillic…).
OcrScript? ocrScriptFor(String code) {
  if (latinLanguages.contains(code)) return OcrScript.latin;
  return switch (code) {
    'hi' || 'mr' => OcrScript.devanagari,
    'zh' => OcrScript.chinese,
    'ja' => OcrScript.japanese,
    'ko' => OcrScript.korean,
    _ => null,
  };
}

bool canReadFromPhoto(String code) => ocrScriptFor(code) != null;

/// Order of recognizers to try for "Detect language": Latin first, then
/// the script the user most likely reads given the app language.
List<OcrScript> autoScriptOrder(String appLanguage) {
  const rest = [OcrScript.devanagari, OcrScript.chinese, OcrScript.japanese, OcrScript.korean];
  final preferred = ocrScriptFor(appLanguage);
  return [
    OcrScript.latin,
    if (preferred != null && preferred != OcrScript.latin) preferred,
    for (final s in rest)
      if (s != preferred) s,
  ];
}

const _rtlLanguages = {'ar', 'ur', 'fa', 'he'};

bool isRtlLanguage(String code) => _rtlLanguages.contains(code);

/// Translation target to start with: the app's language when the
/// translator supports it, else English.
String defaultTarget(String appLanguage, Set<String> supported) =>
    supported.contains(appLanguage) ? appLanguage : 'en';

enum TextScript { none, latin, devanagari, han, kana, hangul, other }

bool _isCjk(int cp) =>
    (cp >= 0x4E00 && cp <= 0x9FFF) ||
    (cp >= 0x3400 && cp <= 0x4DBF) ||
    (cp >= 0xF900 && cp <= 0xFAFF) ||
    (cp >= 0x3040 && cp <= 0x30FF);

bool _isHangul(int cp) =>
    (cp >= 0xAC00 && cp <= 0xD7AF) ||
    (cp >= 0x1100 && cp <= 0x11FF) ||
    (cp >= 0x3130 && cp <= 0x318F);

TextScript _scriptOf(int cp) {
  if ((cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A) || (cp >= 0xC0 && cp <= 0x24F) ||
      (cp >= 0x1E00 && cp <= 0x1EFF)) {
    return TextScript.latin;
  }
  if (cp >= 0x0900 && cp <= 0x097F) return TextScript.devanagari;
  if (cp >= 0x3040 && cp <= 0x30FF) return TextScript.kana;
  if (_isCjk(cp)) return TextScript.han;
  if (_isHangul(cp)) return TextScript.hangul;
  return TextScript.other;
}

/// Counts letters per script in [text].
Map<TextScript, int> scriptCounts(String text) {
  final counts = <TextScript, int>{};
  for (final m in _letter.allMatches(text)) {
    final s = _scriptOf(m.group(0)!.runes.first);
    counts[s] = (counts[s] ?? 0) + 1;
  }
  return counts;
}

/// Main writing system of [text]. Japanese mixes kanji with kana, so any
/// meaningful amount of kana makes it [TextScript.kana].
TextScript dominantTextScript(String text) {
  final counts = scriptCounts(text);
  if (counts.isEmpty) return TextScript.none;
  final kana = counts[TextScript.kana] ?? 0;
  final han = counts[TextScript.han] ?? 0;
  if (kana > 0 && kana >= (kana + han) * 0.1) {
    counts[TextScript.kana] = kana + han;
    counts.remove(TextScript.han);
  }
  return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

/// Language implied by a script alone (null for Latin: too many languages).
String? languageForScript(TextScript s) => switch (s) {
  TextScript.devanagari => 'hi',
  TextScript.han => 'zh',
  TextScript.kana => 'ja',
  TextScript.hangul => 'ko',
  _ => null,
};

const _legacyCodes = {'iw': 'he', 'in': 'id', 'ji': 'yi', 'nb': 'no', 'fil': 'tl'};

/// Normalises a code from ML Kit text recognition ("en", "zh-Hans", "und",
/// "iw") to a translation language in [supported], or null.
String? normalizeLanguageCode(String? code, Set<String> supported) {
  if (code == null) return null;
  final primary = code.toLowerCase().split(RegExp(r'[-_]')).first.trim();
  if (primary.isEmpty || primary == 'und') return null;
  final c = _legacyCodes[primary] ?? primary;
  return supported.contains(c) ? c : null;
}

int letterCount(String text) => _letter.allMatches(text).length;

/// Source language for each text in "Detect language" mode.
///
/// Uses what ML Kit reported for each piece (or what the script implies),
/// then folds rare or very short guesses into the main language of the
/// same script — ML Kit often labels "OK" or "Menu" as some other Latin
/// language, and each extra language would mean another download. Latin
/// text with no usable guess falls back to [fallback].
List<String> assignLanguages(
  List<({String text, String? detected})> items, {
  required Set<String> supported,
  String fallback = 'en',
  double minShare = 0.15,
}) {
  final scripts = [for (final it in items) dominantTextScript(it.text)];
  final guesses = <String?>[
    for (var i = 0; i < items.length; i++)
      _guess(items[i].detected, scripts[i], supported),
  ];
  final weight = <String, int>{};
  var total = 0;
  for (var i = 0; i < items.length; i++) {
    final g = guesses[i];
    final n = letterCount(items[i].text);
    total += n;
    if (g != null) weight[g] = (weight[g] ?? 0) + n;
  }
  String? topFor(OcrScript? script) {
    String? best;
    var bestW = -1;
    weight.forEach((lang, w) {
      if (script != null && ocrScriptFor(lang) != script) return;
      if (w > bestW) {
        best = lang;
        bestW = w;
      }
    });
    return best;
  }

  final latinMain = topFor(OcrScript.latin) ?? fallback;
  return [
    for (var i = 0; i < items.length; i++)
      () {
        final g = guesses[i];
        final isLatin = scripts[i] == TextScript.latin || scripts[i] == TextScript.none;
        if (g == null) return isLatin ? latinMain : (topFor(null) ?? fallback);
        final script = ocrScriptFor(g);
        final mainOfScript = topFor(script) ?? g;
        final share = total == 0 ? 0 : (weight[g] ?? 0) / total;
        if (g != mainOfScript && (share < minShare || letterCount(items[i].text) < 4)) {
          return mainOfScript;
        }
        return g;
      }(),
  ];
}

String? _guess(String? detected, TextScript script, Set<String> supported) {
  final fromScript = languageForScript(script);
  final d = normalizeLanguageCode(detected, supported);
  if (d == null) return fromScript;
  // Trust the script over a contradicting guess (e.g. Hindi text tagged "en").
  if (fromScript != null && ocrScriptFor(d) != ocrScriptFor(fromScript)) {
    return fromScript;
  }
  if (script == TextScript.latin && ocrScriptFor(d) != OcrScript.latin) return null;
  return d;
}

/// The language covering the most letters, for the "Detected: …" label.
String? mainLanguage(List<String> languages, List<String> texts) {
  final w = <String, int>{};
  for (var i = 0; i < languages.length && i < texts.length; i++) {
    w[languages[i]] = (w[languages[i]] ?? 0) + letterCount(texts[i]);
  }
  if (w.isEmpty) return null;
  return w.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

// ─────────────────────────────────────────────────────────────────────────────
//  Recognition quality (for "Detect language" script fallback)
// ─────────────────────────────────────────────────────────────────────────────

const _defaultConfidence = 0.7;

/// Confidence-weighted letter count: higher means more real text was read.
double recognitionScore(List<OcrLineData> lines) {
  var s = 0.0;
  for (final l in lines) {
    s += letterCount(l.text) * (l.confidence ?? _defaultConfidence);
  }
  return s;
}

/// Share of letters on lines read with low confidence — a Latin reader
/// looking at Hindi or Chinese produces lots of those.
double lowConfidenceShare(List<OcrLineData> lines, {double threshold = 0.5}) {
  var low = 0, all = 0;
  for (final l in lines) {
    final n = letterCount(l.text);
    all += n;
    if ((l.confidence ?? _defaultConfidence) < threshold) low += n;
  }
  return all == 0 ? 1 : low / all;
}

/// Whether a read is clean enough to stop trying other scripts.
bool isConfidentRead(List<OcrLineData> lines, {double maxLowShare = 0.2}) {
  final letters = lines.fold<int>(0, (s, l) => s + letterCount(l.text));
  return letters >= 4 && lowConfidenceShare(lines) <= maxLowShare;
}
