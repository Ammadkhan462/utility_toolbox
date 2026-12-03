import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';

/// Solid RGBA image with an optional filled rectangle.
Uint8List _image(int w, int h, int argb, {Rect? rect, List<Rect> rects = const [], int? rectArgb}) {
  final px = Uint8List(w * h * 4);
  final all = [?rect, ...rects];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inRect = all.any((r) => r.contains(Offset(x + 0.5, y + 0.5)));
      final c = inRect ? rectArgb! : argb;
      final o = (y * w + x) * 4;
      px[o] = (c >> 16) & 0xFF;
      px[o + 1] = (c >> 8) & 0xFF;
      px[o + 2] = c & 0xFF;
      px[o + 3] = 0xFF;
    }
  }
  return px;
}

OcrLineData _line(String text, double left, double top, double width, {double height = 20, String? lang, double? conf}) =>
    OcrLineData(
      text: text,
      quad: TextQuad.fromRect(Rect.fromLTWH(left, top, width, height)),
      language: lang,
      confidence: conf,
    );

OcrBlockData _block(List<OcrLineData> lines, {String? lang}) {
  var r = lines.first.quad.bounds;
  for (final l in lines) {
    r = r.expandToInclude(l.quad.bounds);
  }
  return OcrBlockData(lines: lines, quad: TextQuad.fromRect(r), language: lang);
}

const _supported = {
  'en', 'es', 'fr', 'de', 'hi', 'mr', 'zh', 'ja', 'ko', 'ur', 'ar', 'id', 'pt', 'tr', 'ru', 'bn', 'it', 'he', //
};

void main() {
  group('TextQuad', () {
    test('axis-aligned corners keep their rect', () {
      final q = TextQuad.fromCorners(
        const [Offset(10, 20), Offset(110, 20), Offset(110, 50), Offset(10, 50)],
        Rect.zero,
      );
      expect(q.angle, 0);
      expect(q.width, 100);
      expect(q.height, 30);
      expect(q.bounds, const Rect.fromLTRB(10, 20, 110, 50));
    });

    test('rotated corners give the angle, true size and hit testing', () {
      // A 100×20 box rotated by 30° around (200, 200).
      const angle = math.pi / 6;
      const q0 = TextQuad(center: Offset(200, 200), width: 100, height: 20, angle: angle);
      final q = TextQuad.fromCorners(q0.corners, Rect.zero);
      expect(q.angle, closeTo(angle, 1e-9));
      expect(q.width, closeTo(100, 1e-9));
      expect(q.height, closeTo(20, 1e-9));
      expect(q.center.dx, closeTo(200, 1e-9));
      // Along the rotated axis: inside. Same distance straight down: outside.
      final along = const Offset(200, 200) + Offset(math.cos(angle), math.sin(angle)) * 45;
      expect(q.contains(along), isTrue);
      expect(q.contains(const Offset(200, 245)), isFalse);
    });

    test('degenerate corners fall back to the bounding box', () {
      final q = TextQuad.fromCorners(const [Offset(5, 5), Offset(5, 5), Offset(5, 5), Offset(5, 5)],
          const Rect.fromLTWH(0, 0, 40, 10));
      expect(q.bounds, const Rect.fromLTWH(0, 0, 40, 10));
      expect(TextQuad.fromCorners(const [], const Rect.fromLTWH(1, 2, 3, 4)).width, 3);
    });

    test('growTo keeps the top edge and stays inside the image', () {
      final q = TextQuad.fromRect(const Rect.fromLTWH(10, 10, 50, 20));
      final g = q.growTo(40, const Size(100, 100));
      expect(g.bounds, const Rect.fromLTWH(10, 10, 50, 40));
      final low = TextQuad.fromRect(const Rect.fromLTWH(10, 80, 50, 15)).growTo(40, const Size(100, 100));
      expect(low.bounds.bottom, closeTo(100, 1e-9));
      expect(low.height, 40);
    });
  });

  group('sampleBorderColor', () {
    test('averages the ring outside the text, ignoring the glyphs', () {
      // Light-blue sign with dark text strokes filling the text box.
      const bg = 0xFF64B4F0;
      final px = _image(100, 60, bg, rect: const Rect.fromLTWH(20, 20, 60, 20), rectArgb: 0xFF101010);
      final c = sampleBorderColor(px, 100, 60, TextQuad.fromRect(const Rect.fromLTWH(20, 20, 60, 20)))!;
      expect(c, bg);
    });

    test('trims stray dark pixels that touch the border', () {
      const bg = 0xFFFFFFFF;
      // A dark descender crossing the ring on one side.
      final px = _image(100, 60, bg, rect: const Rect.fromLTWH(30, 15, 6, 40), rectArgb: 0xFF000000);
      final c = sampleBorderColor(px, 100, 60, TextQuad.fromRect(const Rect.fromLTWH(20, 20, 60, 20)))!;
      expect(relativeLuminance(c), greaterThan(0.95));
    });

    test('works at image edges and returns null when fully outside', () {
      final px = _image(40, 40, 0xFF336699);
      expect(sampleBorderColor(px, 40, 40, TextQuad.fromRect(const Rect.fromLTWH(0, 0, 40, 10))), 0xFF336699);
      expect(sampleBorderColor(px, 40, 40, TextQuad.fromRect(const Rect.fromLTWH(200, 200, 10, 10))), isNull);
      expect(sampleBorderColor(Uint8List(4), 40, 40, TextQuad.fromRect(const Rect.fromLTWH(0, 0, 4, 4))), isNull);
    });

    test('follows rotated boxes instead of their axis-aligned bounds', () {
      const bg = 0xFFE0C070;
      // Dark patches in the corners of the rotated box's bounding rect: an
      // axis-aligned ring would pick them up, the rotated ring must not.
      final px = _image(200, 200, bg, rects: const [
        Rect.fromLTWH(44, 44, 12, 12),
        Rect.fromLTWH(144, 44, 12, 12),
        Rect.fromLTWH(44, 144, 12, 12),
        Rect.fromLTWH(144, 144, 12, 12),
      ], rectArgb: 0xFF000000);
      const q = TextQuad(center: Offset(100, 100), width: 120, height: 30, angle: math.pi / 4);
      expect(sampleBorderColor(px, 200, 200, q), bg);
    });
  });

  group('contrast', () {
    test('dark text on light, light text on dark', () {
      expect(contrastingTextColor(0xFFFFFFFF), textDark);
      expect(contrastingTextColor(0xFFFFEB3B), textDark); // yellow sign
      expect(contrastingTextColor(0xFF000000), textLight);
      expect(contrastingTextColor(0xFF1B5E20), textLight); // green road sign
      expect(contrastingTextColor(0xFFC62828), textLight); // red
    });

    test('chosen colour always reaches at least 4.5:1 on mid tones', () {
      for (var v = 0; v <= 255; v += 15) {
        final bg = 0xFF000000 | (v << 16) | (v << 8) | v;
        expect(contrastRatio(bg, contrastingTextColor(bg)), greaterThanOrEqualTo(4.5), reason: 'grey $v');
      }
    });
  });

  group('text fitting', () {
    // Fake measurer: monospace glyphs 0.5 em wide, 1.2 em line height,
    // greedy wrapping by words.
    bool fits(String text, double w, double h, double size) {
      final words = text.split(' ');
      final cw = size * 0.5;
      var lines = 1;
      var x = 0.0;
      for (final word in words) {
        final ww = word.length * cw;
        if (ww > w) return false;
        final need = x == 0 ? ww : x + cw + ww;
        if (need <= w) {
          x = need;
        } else {
          lines++;
          x = ww;
        }
      }
      return lines * size * 1.2 <= h;
    }

    test('returns max when it already fits and min when nothing does', () {
      expect(fitFontSize(minSize: 8, maxSize: 20, fits: (_) => true), 20);
      expect(fitFontSize(minSize: 8, maxSize: 20, fits: (_) => false), 8);
      expect(fitFontSize(minSize: 8, maxSize: 6, fits: (_) => true), 8);
    });

    test('finds the largest size that fits, within precision', () {
      const text = 'Please keep the door closed at all times';
      final size = fitFontSize(minSize: 4, maxSize: 60, fits: (s) => fits(text, 200, 60, s));
      expect(fits(text, 200, 60, size), isTrue);
      expect(fits(text, 200, 60, size + 0.6), isFalse);
    });

    test('longer translations get smaller fonts', () {
      double sizeFor(String t) => fitFontSize(minSize: 4, maxSize: 40, fits: (s) => fits(t, 160, 40, s));
      expect(sizeFor('Exit'), greaterThan(sizeFor('Exit through the back door')));
    });

    test('estimate is close to the measured size and bounded by the box', () {
      const box = Size(300, 60);
      final est = estimateFontSize(box, 40);
      expect(est, lessThanOrEqualTo(box.height / 1.2));
      expect(est, greaterThan(5));
      expect(estimateFontSize(const Size(400, 30), 1), closeTo(25, 1e-9)); // one line fills height
      expect(estimateFontSize(Size.zero, 10), 0);
    });

    test('max size follows the original line height; min scales with the photo', () {
      final q = TextQuad.fromRect(const Rect.fromLTWH(0, 0, 100, 60));
      expect(maxFontSizeFor(q, 3), closeTo(17, 1e-9));
      expect(minFontSizeFor(400, 300), 8);
      expect(minFontSizeFor(1920, 1440), closeTo(14.4, 1e-9));
    });
  });

  group('grouping and order', () {
    test('wrapped paragraph becomes one unit with joined lines', () {
      final b = _block([
        _line('Visitors must sign in at the', 10, 10, 300),
        _line('reception desk before going', 10, 34, 290),
        _line('upstairs.', 10, 58, 90),
      ]);
      final units = buildUnits([b]);
      expect(units, hasLength(1));
      expect(units.single.text, 'Visitors must sign in at the reception desk before going upstairs.');
      expect(units.single.lineCount, 3);
    });

    test('a left-aligned menu becomes one unit per line', () {
      final b = _block([
        _line('Chicken Tikka', 10, 10, 130),
        _line('Seekh Kebab', 10, 34, 110),
        _line('Malai Boti', 10, 58, 100),
        _line('Vegetable Biryani with Raita', 10, 82, 260),
      ]);
      expect(looksLikeList(b.lines), isTrue);
      final units = buildUnits([b]);
      expect(units.map((u) => u.text), ['Chicken Tikka', 'Seekh Kebab', 'Malai Boti', 'Vegetable Biryani with Raita']);
      expect(units.every((u) => u.lineCount == 1), isTrue);
    });

    test('centred sign lines stay together', () {
      final lines = [
        _line('NO', 80, 10, 40),
        _line('PARKING', 50, 34, 100),
        _line('ANY TIME', 45, 58, 110),
      ];
      expect(looksLikeList(lines), isFalse);
      expect(buildUnits([_block(lines)]).single.text, 'NO PARKING ANY TIME');
    });

    test('bullets always split, lower-case continuations never do', () {
      expect(looksLikeList([_line('• Tea', 0, 0, 50), _line('• Coffee with milk', 0, 24, 160)]), isTrue);
      expect(
        looksLikeList([
          _line('Open daily', 0, 0, 200),
          _line('from nine', 0, 24, 90),
          _line('until late', 0, 48, 80),
        ]),
        isFalse,
      );
    });

    test('joinLines fixes hyphenation and keeps CJK unspaced', () {
      expect(joinLines(['The transla-', 'tion is ready']), 'The translation is ready');
      expect(joinLines(['Well-', 'Known']), 'Well- Known');
      expect(joinLines(['出口は', '右です'], noSpaces: true), '出口は右です');
      expect(joinLines(['  a ', '', ' b']), 'a b');
    });

    test('reading order: rows top to bottom, then left to right', () {
      final boxes = [
        const Rect.fromLTWH(200, 12, 50, 20), // row 1, right
        const Rect.fromLTWH(10, 100, 80, 20), // row 2
        const Rect.fromLTWH(10, 10, 80, 20), // row 1, left
        const Rect.fromLTWH(150, 104, 40, 20), // row 2, right (slightly lower)
      ];
      expect(readingOrder(boxes), [2, 0, 1, 3]);
      expect(readingOrder(boxes, rtl: true), [0, 2, 3, 1]);
      expect(readingOrder(const []), isEmpty);
    });

    test('buildUnits orders blocks and skips empty lines', () {
      final units = buildUnits([
        _block([_line('Second', 10, 100, 80)]),
        _block([_line('  ', 10, 50, 80)]),
        _block([_line('First', 10, 10, 80)]),
      ]);
      expect(units.map((u) => u.text), ['First', 'Second']);
    });

    test('needsTranslation skips prices and symbols', () {
      expect(needsTranslation('Rs. 450'), isTrue); // "Rs" is a word
      expect(needsTranslation('450/-'), isFalse);
      expect(needsTranslation(r'$12.99'), isFalse);
      expect(needsTranslation('0300-1234567'), isFalse);
      expect(needsTranslation('A'), isFalse);
      expect(needsTranslation('出'), isTrue);
      expect(needsTranslation('Exit'), isTrue);
    });
  });

  group('languages and scripts', () {
    test('language → recognizer script', () {
      expect(ocrScriptFor('en'), OcrScript.latin);
      expect(ocrScriptFor('id'), OcrScript.latin);
      expect(ocrScriptFor('tr'), OcrScript.latin);
      expect(ocrScriptFor('vi'), OcrScript.latin);
      expect(ocrScriptFor('hi'), OcrScript.devanagari);
      expect(ocrScriptFor('mr'), OcrScript.devanagari);
      expect(ocrScriptFor('zh'), OcrScript.chinese);
      expect(ocrScriptFor('ja'), OcrScript.japanese);
      expect(ocrScriptFor('ko'), OcrScript.korean);
      for (final c in ['ur', 'ar', 'bn', 'ru', 'fa', 'th', 'ta', 'el', 'he']) {
        expect(ocrScriptFor(c), isNull, reason: c);
        expect(canReadFromPhoto(c), isFalse, reason: c);
      }
    });

    test('auto order starts with Latin and prefers the app script next', () {
      expect(autoScriptOrder('en'), [
        OcrScript.latin,
        OcrScript.devanagari,
        OcrScript.chinese,
        OcrScript.japanese,
        OcrScript.korean,
      ]);
      expect(autoScriptOrder('ja').take(2), [OcrScript.latin, OcrScript.japanese]);
      expect(autoScriptOrder('ur').toSet().length, OcrScript.values.length);
    });

    test('rtl and default target', () {
      expect(isRtlLanguage('ur'), isTrue);
      expect(isRtlLanguage('ar'), isTrue);
      expect(isRtlLanguage('en'), isFalse);
      expect(defaultTarget('ur', _supported), 'ur');
      expect(defaultTarget('xx', _supported), 'en');
    });

    test('script detection', () {
      expect(dominantTextScript('Hello world'), TextScript.latin);
      expect(dominantTextScript('नमस्ते दुनिया'), TextScript.devanagari);
      expect(dominantTextScript('欢迎光临'), TextScript.han);
      expect(dominantTextScript('いらっしゃいませ 東京'), TextScript.kana);
      expect(dominantTextScript('안녕하세요'), TextScript.hangul);
      expect(dominantTextScript('سلام'), TextScript.other);
      expect(dominantTextScript('123 - 456'), TextScript.none);
    });

    test('normalizes ML Kit codes', () {
      expect(normalizeLanguageCode('en', _supported), 'en');
      expect(normalizeLanguageCode('zh-Hans', _supported), 'zh');
      expect(normalizeLanguageCode('iw', _supported), 'he');
      expect(normalizeLanguageCode('in', _supported), 'id');
      expect(normalizeLanguageCode('und', _supported), isNull);
      expect(normalizeLanguageCode('', _supported), isNull);
      expect(normalizeLanguageCode(null, _supported), isNull);
      expect(normalizeLanguageCode('xx', _supported), isNull);
    });

    test('assignLanguages folds rare Latin guesses into the main language', () {
      final langs = assignLanguages(
        [
          (text: 'Bienvenidos a nuestro restaurante', detected: 'es'),
          (text: 'Platos del día y bebidas frías', detected: 'es'),
          (text: 'Menu', detected: 'it'),
          (text: 'Abierto todos los días', detected: 'und'),
        ],
        supported: _supported,
      );
      expect(langs, ['es', 'es', 'es', 'es']);
    });

    test('assignLanguages keeps other scripts apart (Hindi + English sign)', () {
      final langs = assignLanguages(
        [
          (text: 'रेलवे स्टेशन', detected: 'hi'),
          (text: 'Railway Station', detected: 'en'),
          (text: 'प्रवेश', detected: 'en'), // contradicting guess: trust the script
        ],
        supported: _supported,
      );
      expect(langs, ['hi', 'en', 'hi']);
    });

    test('assignLanguages falls back when nothing is detected', () {
      expect(
        assignLanguages([(text: 'Hello there', detected: null)], supported: _supported, fallback: 'id'),
        ['id'],
      );
      expect(assignLanguages([(text: '出口', detected: null)], supported: _supported), ['zh']);
      expect(assignLanguages([(text: '非常口です', detected: 'zh')], supported: _supported), ['ja']);
    });

    test('mainLanguage weighs by letters', () {
      expect(mainLanguage(['en', 'hi'], ['Hi', 'रेलवे स्टेशन पर आपका स्वागत है']), 'hi');
      expect(mainLanguage(const [], const []), isNull);
    });
  });

  group('recognition quality', () {
    test('confident Latin read stops the search; garbage does not', () {
      final good = [_line('Welcome to Lahore', 0, 0, 100, conf: 0.95), _line('Exit', 0, 30, 40, conf: 0.9)];
      final garbage = [_line('fHT ziRa', 0, 0, 100, conf: 0.3), _line('Exit', 0, 30, 40, conf: 0.9)];
      expect(isConfidentRead(good), isTrue);
      expect(isConfidentRead(garbage), isFalse);
      expect(lowConfidenceShare(garbage), closeTo(7 / 11, 1e-9));
      expect(recognitionScore(good), greaterThan(recognitionScore(garbage)));
      expect(isConfidentRead(const []), isFalse);
    });

    test('missing confidence counts as moderate', () {
      final lines = [_line('Hello there', 0, 0, 100)];
      expect(isConfidentRead(lines), isTrue);
      expect(recognitionScore(lines), closeTo(10 * 0.7, 1e-9));
    });
  });
}
