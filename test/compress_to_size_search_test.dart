import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:utility_toolbox/features/compress_to_size/logic/image_pipeline.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_search.dart';

/// A photo-like synthetic image: smooth gradients plus fine noise, so JPEG
/// size changes gradually with quality like it does for real photos.
img.Image photoLike(int w, int h, {int seed = 7}) {
  final rnd = math.Random(seed);
  final image = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final n = rnd.nextInt(48) - 24;
      final r = (x * 255 ~/ w + n).clamp(0, 255);
      final g = (y * 255 ~/ h + n).clamp(0, 255);
      final b = (((x + y) * 3) % 255 + n).clamp(0, 255);
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

/// Model encoder: size ∝ pixels × a quality curve (deterministic).
AttemptFn<int> modelEncoder(int w, int h, {double bytesPerPixelAt100 = 1.2, List<(double, int)>? log}) =>
    (scale, q) async {
      log?.add((scale, q));
      final s = scaledSize(w, h, scale);
      final curve = 0.04 + 0.96 * math.pow(q / 100, 2.2);
      final size = (s.width * s.height * bytesPerPixelAt100 * curve).round() + 600;
      return SearchAttempt(scale: scale, quality: q, size: size, payload: size);
    };

void main() {
  group('search with a model encoder', () {
    test('lands between 90% and 100% of the target', () async {
      for (final target in [20000, 50000, 100000, 500000]) {
        final r = await searchToTarget(
          SearchSpec(targetBytes: target, minScale: minScaleFor(3000)),
          modelEncoder(4000, 3000),
        );
        expect(r.fits, isTrue, reason: 'target $target');
        expect(r.best.size, lessThanOrEqualTo(target));
        expect(r.best.size, greaterThanOrEqualTo(target * 0.9), reason: 'target $target');
      }
    });

    test('never upscales and never goes below the minimum size', () async {
      final log = <(double, int)>[];
      await searchToTarget(
        SearchSpec(targetBytes: 3000, minScale: minScaleFor(3000)),
        modelEncoder(4000, 3000, log: log),
      );
      for (final (scale, _) in log) {
        expect(scale, lessThanOrEqualTo(1.0));
        expect(scale, greaterThanOrEqualTo(minScaleFor(3000) - 1e-9));
      }
    });

    test('keeps the best quality when the full size already fits', () async {
      final r = await searchToTarget(const SearchSpec(targetBytes: 10 * 1000 * 1000), modelEncoder(400, 300));
      expect(r.fits, isTrue);
      expect(r.best.quality, 95);
      expect(r.best.scale, 1.0);
      expect(r.attempts, 1);
    });

    test('unreachable target reports the smallest file it could make', () async {
      final r = await searchToTarget(
        const SearchSpec(targetBytes: 1000, allowDownscale: false),
        modelEncoder(300, 300),
      );
      expect(r.fits, isFalse);
      expect(r.best.quality, 10);
      expect(r.best.scale, 1.0);
      expect(r.best.size, greaterThan(1000));
    });

    test('can be cancelled', () async {
      final cancel = CancelToken()..cancel();
      expect(
        () => searchToTarget(const SearchSpec(targetBytes: 5000), modelEncoder(400, 300), cancel: cancel),
        throwsA(isA<SearchCancelled>()),
      );
    });
  });

  group('search with real JPEG encoding', () {
    final base = photoLike(480, 360);

    test('hits the target within 90–100% at full size', () async {
      final full = encodeJpeg(base, 95).length;
      final target = (full * 0.45).round();
      final r = await searchImage(base, target);
      expect(r.fits, isTrue);
      expect(r.image.bytes.length, lessThanOrEqualTo(target));
      expect(r.image.bytes.length, greaterThanOrEqualTo(target * 0.9));
      expect(jpegSize(r.image.bytes), (width: r.image.width, height: r.image.height));
    });

    test('downscales when even low quality is too big', () async {
      final atGood = encodeJpeg(base, 50).length;
      final target = (atGood * 0.3).round();
      final r = await searchImage(base, target);
      expect(r.fits, isTrue);
      expect(r.image.bytes.length, lessThanOrEqualTo(target));
      expect(r.image.width, lessThan(480));
      expect(r.image.height, lessThan(360));
      // Aspect ratio is kept.
      expect(r.image.width / r.image.height, closeTo(480 / 360, 0.02));
      expect(math.min(r.image.width, r.image.height), greaterThanOrEqualTo(100));
    });

    test('reports the minimum when the target is impossible', () async {
      final r = await searchImage(base, 700);
      expect(r.fits, isFalse);
      expect(r.quality, 10);
      expect(r.image.bytes.length, greaterThan(700));
      expect(math.min(r.image.width, r.image.height), 100);
    });

    test('exact dimensions are kept even when the target is out of reach', () async {
      final r = await compressImageInDart(
        DartImageJob(source: encodeJpeg(base, 95), targetBytes: 2000, exactWidth: 200, exactHeight: 230),
      );
      expect((r.image.width, r.image.height), (200, 230));
      expect(jpegSize(r.image.bytes), (width: 200, height: 230));
      if (!r.fits) expect(r.quality, 10);
    });

    test('exact dimensions with a reachable target', () async {
      final r = await compressImageInDart(
        DartImageJob(
          source: encodeJpeg(base, 95),
          targetBytes: 12000,
          exactWidth: 140,
          exactHeight: 60,
          fit: FitMode.pad,
        ),
      );
      expect(r.fits, isTrue);
      expect((r.image.width, r.image.height), (140, 60));
      expect(r.image.bytes.length, lessThanOrEqualTo(12000));
    });
  });

  group('pipeline helpers', () {
    test('transparent PNG is flattened onto white', () {
      final rgba = img.Image(width: 20, height: 20, numChannels: 4)..clear(img.ColorRgba8(0, 0, 0, 0));
      final png = img.encodePng(rgba);
      final prepared = prepareBaseInDart(png);
      expect(prepared.hadTransparency, isTrue);
      final back = img.decodeJpg(prepared.jpeg)!;
      final p = back.getPixel(10, 10);
      expect(p.r, greaterThan(240));
      expect(p.g, greaterThan(240));
      expect(p.b, greaterThan(240));
    });

    test('pad mode adds white bands', () {
      final black = img.Image(width: 100, height: 50)..clear(img.ColorRgb8(0, 0, 0));
      final out = fitExact(black, 100, 100, FitMode.pad);
      expect((out.width, out.height), (100, 100));
      expect(out.getPixel(50, 5).r, 255); // top band
      expect(out.getPixel(50, 50).r, 0); // photo
    });

    test('corrupt bytes are reported as undecodable', () {
      expect(() => prepareBaseInDart(Uint8List.fromList([1, 2, 3, 4, 5])), throwsA(isA<UndecodableImage>()));
    });

    test('rebuilt PDF stays within the size estimate', () async {
      final jpg = encodeJpeg(photoLike(120, 160), 60);
      const pages = 5;
      final pdf = await buildImagePdf([for (var i = 0; i < pages; i++) PdfPageImage(jpg, 595, 842)]);
      expect(String.fromCharCodes(pdf.take(4)), '%PDF');
      expect(pdf.length, lessThanOrEqualTo(estimatePdfBytes([jpg.length], pages)));
      expect(pdf.length, greaterThan(jpg.length * pages));
    });
  });
}
