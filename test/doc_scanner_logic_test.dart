import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';

void main() {
  group('units', () {
    test('mm to points', () {
      expect(mmToPt(25.4), closeTo(72, 1e-9));
      expect(mmToPt(210), closeTo(595.276, 1e-3));
      expect(mmToPt(297), closeTo(841.89, 1e-2));
    });
  });

  group('page size', () {
    test('A4 follows the image orientation', () {
      final portrait = pageSizeFor(ScanPageSize.a4, 1000, 1400);
      expect(portrait.width, closeTo(595.28, 0.01));
      expect(portrait.height, closeTo(841.89, 0.01));
      final landscape = pageSizeFor(ScanPageSize.a4, 1400, 1000);
      expect(landscape.width, closeTo(841.89, 0.01));
      expect(landscape.height, closeTo(595.28, 0.01));
    });

    test('Letter is 8.5 × 11 in', () {
      final s = pageSizeFor(ScanPageSize.letter, 800, 1000);
      expect(s.width, closeTo(612, 0.01));
      expect(s.height, closeTo(792, 0.01));
    });

    test('fit keeps the image aspect with an A4 long side', () {
      final s = pageSizeFor(ScanPageSize.fit, 600, 1800);
      expect(s.height, closeTo(841.89, 0.01));
      expect(s.width / s.height, closeTo(600 / 1800, 1e-9));
    });

    test('image is centred and contained', () {
      final box = fitImageOnPage(pageWidth: 600, pageHeight: 800, imageWidth: 300, imageHeight: 300);
      expect(box.width, 600);
      expect(box.height, 600);
      expect(box.left, 0);
      expect(box.bottom, 100);
    });
  });

  group('OCR text placement', () {
    const image = PdfBox(0, 0, 600, 800);

    test('maps a line box into page points (bottom-left origin)', () {
      final p = placeTextLine(
        box: const NormBox(0.1, 0.25, 0.5, 0.05),
        image: image,
        ascent: 0.8,
        descent: -0.2,
        advanceEm: 10,
      )!;
      // Box: x 60..360, top 200 from the top → bottom edge 800 - 240 = 560.
      expect(p.x, closeTo(60, 1e-9));
      expect(p.fontSize, closeTo(40, 1e-9)); // 40 pt tall box / 1 em
      expect(p.baseline, closeTo(560 + 0.2 * 40, 1e-9));
      // Natural width 10 em × 40 = 400 pt, box is 300 pt.
      expect(p.hScale, closeTo(0.75, 1e-9));
    });

    test('respects the image offset on the page', () {
      final p = placeTextLine(
        box: const NormBox(0, 0, 1, 0.1),
        image: const PdfBox(20, 100, 500, 400),
        ascent: 0.75,
        descent: -0.25,
        advanceEm: 5,
      )!;
      expect(p.x, 20);
      // Top line of the image: bottom edge at 100 + 0.9 × 400 = 460.
      expect(p.baseline, closeTo(460 + 0.25 * 40, 1e-9));
    });

    test('clamps boxes that spill off the image and drops tiny ones', () {
      final p = placeTextLine(
        box: const NormBox(0.9, 0.5, 0.5, 0.1),
        image: image,
        ascent: 0.8,
        descent: -0.2,
        advanceEm: 1,
      )!;
      expect(p.x, closeTo(540, 1e-9));
      expect(p.hScale, closeTo(60 / 80, 1e-9));
      expect(
        placeTextLine(box: const NormBox(0.5, 0.5, 0.0001, 0.1), image: image, ascent: 1, descent: 0, advanceEm: 1),
        isNull,
      );
    });
  });

  group('images', () {
    test('downscale keeps aspect and never enlarges', () {
      expect(downscaleTarget(4000, 3000, 2000), (width: 2000, height: 1500));
      expect(downscaleTarget(1000, 3000, 1400), (width: 467, height: 1400));
      expect(downscaleTarget(800, 600, 2000), (width: 800, height: 600));
      expect(downscaleTarget(4000, 3000, null), (width: 4000, height: 3000));
    });

    test('quality presets get smaller', () {
      final small = qualityPreset(ScanQuality.small);
      final standard = qualityPreset(ScanQuality.standard);
      final high = qualityPreset(ScanQuality.high);
      expect(small.maxLongSide! < standard.maxLongSide!, isTrue);
      expect(small.jpegQuality < standard.jpegQuality, isTrue);
      expect(high.maxLongSide, isNull);
    });
  });

  group('file names', () {
    test('default name is sortable with ASCII digits', () {
      expect(defaultScanName('Scan', DateTime(2026, 12, 3, 14, 5)), 'Scan 2026-12-03 14-05');
      expect(defaultScanName('', DateTime(2026, 1, 9, 7, 0)), '2026-01-09 07-00');
      expect(defaultScanName('स्कैन', DateTime(2026, 12, 3, 9, 30)), 'स्कैन 2026-12-03 09-30');
    });

    test('sanitize removes characters file systems reject', () {
      expect(sanitizeFileName('  my: report/2026?  ', fallback: 'x'), 'my report 2026');
      expect(sanitizeFileName('Bill.pdf', fallback: 'x'), 'Bill');
      expect(sanitizeFileName('...', fallback: 'Scan 1'), 'Scan 1');
      expect(sanitizeFileName('   ', fallback: 'Scan 1'), 'Scan 1');
      expect(sanitizeFileName('a' * 200, fallback: 'x').length, 80);
      expect(sanitizeFileName('شناختی کارڈ', fallback: 'x'), 'شناختی کارڈ');
    });

    test('page image names', () {
      expect(pageImageName('Scan', 0, 1), 'Scan');
      expect(pageImageName('Scan', 1, 3), 'Scan 2');
    });
  });

  group('scripts and fonts', () {
    test('latin-1 normalisation', () {
      expect(normalizeForLatin1('It’s “fine” – ok…'), 'It\'s "fine" - ok...');
      expect(isLatin1(normalizeForLatin1('Café — 10€')), isFalse);
      expect(isLatin1('Café'), isTrue);
    });

    test('script detection', () {
      expect(scriptOf('Hello 123'), TextScript.latin1);
      expect(scriptOf('नाम: राम'), TextScript.devanagari);
      expect(scriptOf('名前 Name'), TextScript.cjk);
      expect(scriptOf('한국어'), TextScript.cjk);
      expect(scriptOf('Привет'), TextScript.other);
      expect(scriptOf('Şehir'), TextScript.other);
    });

    test('font candidates by file name', () {
      const files = [
        'Roboto-Regular.ttf',
        'NotoSansDevanagari-Bold.otf',
        'NotoSansDevanagariUI-VF.ttf',
        'NotoSansDevanagari-VF.ttf',
        'NotoSerifDevanagari-VF.ttf',
        'NotoSansCJK-Regular.ttc',
        'DroidSansFallbackFull.ttf',
        'NotoSans-Regular.ttf',
      ];
      expect(fontCandidates(TextScript.devanagari, files), [
        'NotoSansDevanagari-VF.ttf',
        'NotoSansDevanagariUI-VF.ttf',
      ]);
      expect(fontCandidates(TextScript.cjk, files), ['DroidSansFallbackFull.ttf']);
      expect(fontCandidates(TextScript.other, files), ['Roboto-Regular.ttf', 'NotoSans-Regular.ttf']);
      expect(fontCandidates(TextScript.latin1, files), isEmpty);
    });

    test('TrueType header check', () {
      expect(isTrueTypeHeader([0, 1, 0, 0, 9]), isTrue);
      expect(isTrueTypeHeader('OTTO'.codeUnits), isFalse);
      expect(isTrueTypeHeader('ttcf'.codeUnits), isFalse);
    });
  });

  group('page list', () {
    test('move and rotate', () {
      expect(moveItem([1, 2, 3, 4], 0, 2), [2, 3, 1, 4]);
      expect(moveItem([1, 2, 3, 4], 3, 0), [4, 1, 2, 3]);
      expect(moveItem([1, 2], 5, 0), [1, 2]);
      expect(addQuarterTurns(0, -1), 3);
      expect(addQuarterTurns(3, 1), 0);
      final page = const ScanPage(7, 'a.jpg').rotated(1);
      expect(page.turns, 1);
      expect(page.ocrKey, '7:1');
    });

    test('export signature changes with anything that changes the file', () {
      String sig({
        ScanQuality q = ScanQuality.standard,
        bool text = true,
        ScanOutput o = ScanOutput.pdf,
        List<ScanPage>? pages,
      }) => exportSignature(
        output: o,
        pageSize: ScanPageSize.a4,
        quality: q,
        searchable: text,
        name: 'Scan',
        pages: pages ?? const [ScanPage(1, 'a'), ScanPage(2, 'b')],
      );
      expect(sig(), sig());
      expect(sig(q: ScanQuality.high), isNot(sig()));
      expect(sig(text: false), isNot(sig()));
      expect(sig(pages: const [ScanPage(2, 'b'), ScanPage(1, 'a')]), isNot(sig()));
      // JPG output ignores the text layer setting.
      expect(sig(o: ScanOutput.jpg, text: false), sig(o: ScanOutput.jpg));
    });
  });
}
