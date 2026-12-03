import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';

void main() {
  group('ReaderPageGeom', () {
    test('rotation swaps the visual size', () {
      expect(const ReaderPageGeom(595, 842).aspect, closeTo(595 / 842, 1e-9));
      expect(const ReaderPageGeom(595, 842, 1).visualSize, const Size(842, 595));
      expect(const ReaderPageGeom(595, 842, 2).visualSize, const Size(595, 842));
    });

    test('broken sizes fall back to A4', () {
      expect(const ReaderPageGeom(0, 0).aspect, closeTo(0.7071, 1e-3));
      expect(const ReaderPageGeom(double.nan, 10).aspect, closeTo(0.7071, 1e-3));
    });
  });

  group('ReaderLayout', () {
    final layout = ReaderLayout.compute([0.5, 1.0, 2.0], 216, gap: 10, sidePadding: 8);

    test('pages fill the width and stack with gaps', () {
      expect(layout.pageWidth, 200);
      expect(layout.heights, [400, 200, 100]);
      expect(layout.tops, [10, 420, 630]);
      expect(layout.totalHeight, 740);
      expect(layout.pageRect(1), const Rect.fromLTWH(8, 420, 200, 200));
    });

    test('pageAt finds the page under a point; gaps belong to the page above', () {
      expect(layout.pageAt(0), 0);
      expect(layout.pageAt(409), 0);
      expect(layout.pageAt(415), 0);
      expect(layout.pageAt(420), 1);
      expect(layout.pageAt(700), 2);
      expect(layout.pageAt(10000), 2);
    });

    test('visible range and current page', () {
      expect(layout.visibleRange(300, 500), (0, 1));
      expect(layout.visibleRange(430, 440), (1, 1));
      expect(layout.currentPage(0, 300), 0);
      expect(layout.currentPage(300, 300), 1); // middle at 450
      expect(layout.currentPage(500, 240), 2); // reached the end
    });

    test('works for a 300-page document', () {
      final big = ReaderLayout.compute(List.filled(300, 0.7071), 400);
      expect(big.pageCount, 300);
      final y = big.tops[250] + 5;
      expect(big.pageAt(y), 250);
    });

    test('empty document', () {
      final empty = ReaderLayout.compute(const [], 400);
      expect(empty.pageAt(100), 0);
      expect(empty.visibleRange(0, 100), (0, -1));
    });
  });

  test('pagesToRender: visible first, then neighbours nearest first, clamped', () {
    expect(pagesToRender(5, 6, 20), [5, 6, 7, 4, 8, 3]);
    expect(pagesToRender(0, 0, 3), [0, 1, 2]);
    expect(pagesToRender(2, 2, 3), [2, 1, 0]);
    expect(pagesToRender(0, -1, 3), isEmpty);
    expect(pagesToRender(0, 0, 0), isEmpty);
  });

  group('render resolution', () {
    test('zoom tiers', () {
      expect(zoomTierFor(1), 0);
      expect(zoomTierFor(1.4), 0);
      expect(zoomTierFor(2), 1);
      expect(zoomTierFor(5), 2);
    });

    test('base width follows the screen but is capped', () {
      expect(
        targetBitmapWidth(pageWidthLogical: 360, devicePixelRatio: 3, aspect: 0.7071, tier: 0),
        1080,
      );
      expect(
        targetBitmapWidth(pageWidthLogical: 600, devicePixelRatio: 3.5, aspect: 0.7071, tier: 0),
        1440,
      );
    });

    test('zoom tiers stay inside the pixel budget', () {
      final w = targetBitmapWidth(pageWidthLogical: 400, devicePixelRatio: 3, aspect: 0.7071, tier: 2);
      final h = w / 0.7071;
      expect(w * h, lessThanOrEqualTo(6000000 * 1.001));
      // A very long thin page (receipt) is limited by its height too.
      final receipt = targetBitmapWidth(pageWidthLogical: 400, devicePixelRatio: 3, aspect: 0.1, tier: 2);
      expect(receipt * (receipt / 0.1), lessThanOrEqualTo(6000000 * 1.001));
    });

    test('dpi for a target width', () {
      expect(dpiForWidth(595, 1190), closeTo(144, 0.01));
      expect(dpiForWidth(0, 1000), 96);
      expect(dpiForWidth(1, 100000), 1200);
    });
  });

  group('page colours', () {
    List<double> apply(List<double> m, List<double> rgb) => [
      for (var row = 0; row < 3; row++)
        m[row * 5] * rgb[0] + m[row * 5 + 1] * rgb[1] + m[row * 5 + 2] * rgb[2] + m[row * 5 + 4],
    ];

    test('day mode needs no filter', () {
      expect(readerColorMatrix(ReaderTheme.day), isNull);
    });

    test('night maps paper to dark and ink to light', () {
      final m = readerColorMatrix(ReaderTheme.night)!;
      final paper = apply(m, [255, 255, 255]);
      final ink = apply(m, [0, 0, 0]);
      final bg = readerPaperColor(ReaderTheme.night);
      expect(paper[0], closeTo(bg.r * 255, 0.5));
      expect(paper[2], closeTo(bg.b * 255, 0.5));
      expect(ink.every((c) => c > 200), isTrue);
    });

    test('sepia keeps paper warm and light', () {
      final m = readerColorMatrix(ReaderTheme.sepia)!;
      final paper = apply(m, [255, 255, 255]);
      expect(paper[0], closeTo(0xF4, 0.5));
      expect(paper[0] > paper[2], isTrue);
      expect(m.length, 20);
    });
  });

  group('search hits', () {
    test('normalises to page fractions with padding and clipping', () {
      final r = normalizeHitRect(const Rect.fromLTWH(100, 200, 50, 10), const Size(500, 1000))!;
      expect(r.left, closeTo((100 - 1.5) / 500, 1e-9));
      expect(r.top, closeTo((200 - 1.5) / 1000, 1e-9));
      expect(r.right, closeTo((150 + 1.5) / 500, 1e-9));
      final edge = normalizeHitRect(const Rect.fromLTWH(490, 0, 50, 10), const Size(500, 1000))!;
      expect(edge.right, 1);
      expect(edge.top, 0);
    });

    test('rejects empty and off-page boxes', () {
      expect(normalizeHitRect(Rect.zero, const Size(500, 500)), isNull);
      expect(normalizeHitRect(const Rect.fromLTWH(600, 600, 10, 10), const Size(500, 500)), isNull);
      expect(normalizeHitRect(const Rect.fromLTWH(1, 1, 10, 10), Size.zero), isNull);
    });

    test('reading order and first hit from the current page', () {
      const a = SearchHit(2, Rect.fromLTWH(0.5, 0.1, 0.1, 0.02));
      const b = SearchHit(2, Rect.fromLTWH(0.1, 0.1, 0.1, 0.02));
      const c = SearchHit(0, Rect.fromLTWH(0.1, 0.9, 0.1, 0.02));
      const d = SearchHit(2, Rect.fromLTWH(0.1, 0.5, 0.1, 0.02));
      final sorted = sortHits([a, b, c, d]);
      expect(sorted, [c, b, a, d]);
      expect(firstHitFrom(sorted, 1), 1);
      expect(firstHitFrom(sorted, 9), 0);
      expect(firstHitFrom(const [], 0), -1);
    });

    test('normalizeForSearch', () {
      expect(normalizeForSearch('  Hello\n\tWORLD  '), 'hello world');
    });
  });

  group('read aloud', () {
    test('textForSpeech joins broken lines and keeps paragraphs', () {
      const raw = 'The quick brown\nfox jumps over the lazy dog.\r\n\r\nNew para-\ngraph here.';
      expect(textForSpeech(raw), 'The quick brown fox jumps over the lazy dog.\nNew paragraph here.');
    });

    test('chunkForSpeech respects the limit and prefers sentence ends', () {
      final sentence = 'This is a sentence that is long enough. ';
      final text = List.filled(200, sentence).join();
      final chunks = chunkForSpeech(text, maxLength: 500);
      expect(chunks.every((c) => c.length <= 500), isTrue);
      expect(chunks.first.endsWith('.'), isTrue);
      expect(chunks.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim(), text.trim());
    });

    test('chunkForSpeech handles text without spaces', () {
      final chunks = chunkForSpeech('x' * 1200, maxLength: 500);
      expect(chunks.map((c) => c.length), [500, 500, 200]);
      expect(chunkForSpeech('   '), isEmpty);
    });

    test('guessSpeechLanguage by script', () {
      expect(guessSpeechLanguage('یہ ایک اردو جملہ ہے', 'ur'), 'ur');
      expect(guessSpeechLanguage('هذه جملة عربية', 'en'), 'ar');
      expect(guessSpeechLanguage('यह एक हिंदी वाक्य है', 'en'), 'hi');
      expect(guessSpeechLanguage('এটি একটি বাংলা বাক্য', 'en'), 'bn');
      expect(guessSpeechLanguage('Это русское предложение', 'en'), 'ru');
      expect(guessSpeechLanguage('The invoice is attached for the month of March', 'de'), 'en');
      expect(guessSpeechLanguage('Die Rechnung liegt bei, bitte prüfen', 'de'), 'de');
      expect(guessSpeechLanguage('Some plain words here', 'ur'), 'en');
      expect(guessSpeechLanguage('12345 !!!', 'fr'), 'fr');
    });
  });
}
