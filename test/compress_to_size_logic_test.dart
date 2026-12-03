import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';

void main() {
  group('sizes', () {
    test('formats decimal units', () {
      expect(formatBytes(820), '820 B');
      expect(formatBytes(48700), '48.7 KB');
      expect(formatBytes(50000), '50 KB');
      expect(formatBytes(150400), '150 KB');
      expect(formatBytes(1234567), '1.2 MB');
      expect(formatBytes(2000000), '2 MB');
    });

    test('target labels and slugs', () {
      expect(targetLabel(50000), '50 KB');
      expect(targetLabel(1000000), '1 MB');
      expect(targetLabel(1500000), '1.5 MB');
      expect(targetSlug(50000), '50kb');
      expect(targetSlug(1500000), '1_5mb');
      expect(toBytes(1.5, SizeUnit.mb), 1500000);
      expect(toBytes(20, SizeUnit.kb), 20000);
    });

    test('chips only offer targets smaller than the file', () {
      expect(chipsFor(120000), [10000, 20000, 50000, 100000]);
      expect(chipsFor(5 * bytesPerMb).last, 2 * bytesPerMb);
      // A tiny file still gets a few chips.
      expect(chipsFor(9000), hasLength(3));
    });

    test('percent saved', () {
      expect(percentSaved(1000, 250), 75);
      expect(percentSaved(1000, 1200), 0);
      expect(percentSaved(5000000, 49000), 99);
    });

    test('parses typed amounts', () {
      expect(parseAmount('50'), 50);
      expect(parseAmount(' 1,5 '), 1.5);
      expect(parseAmount('0'), isNull);
      expect(parseAmount('abc'), isNull);
    });
  });

  group('file kinds', () {
    Uint8List b(List<int> v) => Uint8List.fromList([...v, ...List.filled(16, 0)]);

    test('sniffs magic bytes', () {
      expect(sniffKind(b([0x25, 0x50, 0x44, 0x46, 0x2D])), FileKind.pdf);
      expect(sniffKind(b([0xFF, 0xD8, 0xFF, 0xE0])), FileKind.jpeg);
      expect(sniffKind(b([0x89, 0x50, 0x4E, 0x47])), FileKind.png);
      expect(sniffKind(b([0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 0x57, 0x45, 0x42, 0x50])), FileKind.webp);
      expect(sniffKind(b([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])), FileKind.heic);
    });

    test('finds a PDF header after junk and falls back to the extension', () {
      expect(sniffKind(b([0x0A, 0x0A, 0x25, 0x50, 0x44, 0x46])), FileKind.pdf);
      expect(sniffKind(b([1, 2, 3]), fileName: 'scan.PDF'), FileKind.pdf);
      expect(sniffKind(b([1, 2, 3]), fileName: 'x.bin'), FileKind.unknown);
    });

    test('reads JPEG dimensions from the header', () {
      final jpg = img.encodeJpg(img.Image(width: 37, height: 23));
      expect(jpegSize(jpg), (width: 37, height: 23));
      expect(jpegSize(Uint8List.fromList([1, 2, 3, 4])), isNull);
    });
  });

  group('exact dimensions', () {
    test('crop keeps the centre with the target aspect', () {
      // 400×300 landscape → 200×230 portrait: full height, trimmed sides.
      final p = planFit(400, 300, 200, 230, FitMode.crop);
      expect(p.cropH, 300);
      expect(p.cropW, 261); // 300 × 200/230
      expect(p.cropX, (400 - 261) ~/ 2);
      expect(p.cropY, 0);
      expect((p.drawW, p.drawH), (200, 230));
    });

    test('crop of a tall photo trims top and bottom', () {
      final p = planFit(300, 900, 140, 60, FitMode.crop);
      expect(p.cropW, 300);
      expect(p.cropH, 129); // 300 × 60/140
      expect(p.cropY, (900 - 129) ~/ 2);
    });

    test('pad fits the whole photo and centres it', () {
      final p = planFit(400, 300, 200, 230, FitMode.pad);
      expect(p.drawW, 200);
      expect(p.drawH, 150);
      expect(p.dx, 0);
      expect(p.dy, 40);
      expect(p.cropW, 400);
    });

    test('same aspect needs no crop or padding', () {
      final c = planFit(600, 600, 240, 240, FitMode.crop);
      expect((c.cropX, c.cropY, c.cropW, c.cropH), (0, 0, 600, 600));
      final pad = planFit(600, 600, 240, 240, FitMode.pad);
      expect((pad.dx, pad.dy, pad.drawW, pad.drawH), (0, 0, 240, 240));
    });

    test('keep-aspect helpers', () {
      expect(heightForWidth(4000, 3000, 200), 150);
      expect(widthForHeight(3000, 4000, 400), 300);
      expect(heightForWidth(10, 10000, 1), 1000);
    });
  });

  group('decode helpers', () {
    test('sample size keeps the long side at least 4096', () {
      expect(sampleSizeFor(4000, 3000), 1);
      expect(sampleSizeFor(8160, 6120), 1); // 4080 < 4096 after halving
      expect(sampleSizeFor(16384, 12288), 4);
    });

    test('caps the long side without upscaling', () {
      expect(capLongSide(8000, 6000), (width: 4096, height: 3072));
      expect(capLongSide(800, 600), (width: 800, height: 600));
    });
  });

  test('padding a JPEG reaches the size and keeps the picture', () {
    final small = img.Image(width: 140, height: 60)..clear(img.ColorRgb8(250, 250, 250));
    final jpg = img.encodeJpg(small, quality: 90);
    for (final want in [jpg.length + 1, jpg.length + 5, 15000, 90000]) {
      final padded = padJpeg(jpg, want);
      expect(padded.length, inInclusiveRange(want, want + 3));
      expect(jpegSize(padded), (width: 140, height: 60));
      final back = img.decodeJpg(padded)!;
      expect(back.getPixel(70, 30).r, img.decodeJpg(jpg)!.getPixel(70, 30).r);
    }
    expect(padJpeg(jpg, 10), same(jpg));
  });

  test('output names', () {
    expect(outputBaseName('/storage/DCIM/IMG_2034.HEIC', 50000), 'IMG_2034_50kb');
    expect(outputBaseName(r'C:\x\my photo (1).jpg', 1000000), 'my_photo_1_1mb');
    expect(outputBaseName('/x/.jpg', 20000), 'file_20kb');
  });

  group('pdf estimates', () {
    test('sample pages are spread out and include both ends', () {
      expect(samplePages(4), [0, 1, 2, 3]);
      final s = samplePages(100);
      expect(s.first, 0);
      expect(s.last, 99);
      expect(s, hasLength(6));
      expect(samplePages(7, count: 6), [0, 1, 2, 4, 5, 6]);
    });

    test('render DPI follows the budget per page and the page area', () {
      expect(pdfBaseDpiFor(targetBytes: 2 * bytesPerMb, pageCount: 2), 150);
      expect(pdfBaseDpiFor(targetBytes: 200 * bytesPerKb, pageCount: 4), 120);
      expect(pdfBaseDpiFor(targetBytes: 100 * bytesPerKb, pageCount: 10), 100);
      // A0 poster (≈ 1855 sq in): capped so a page stays ≤ 5 MP.
      expect(pdfBaseDpiFor(targetBytes: 5 * bytesPerMb, pageCount: 1, maxPageAreaSqIn: 1855), 51);
      expect(pdfBaseDpiFor(targetBytes: 5 * bytesPerMb, pageCount: 1, maxPageAreaSqIn: 100000), pdfMinDpi);
    });

    test('estimate scales the sample to every page', () {
      expect(estimatePdfBytes([1000, 3000], 10), 20000 + pdfOverheadBytes(10));
    });
  });
}
