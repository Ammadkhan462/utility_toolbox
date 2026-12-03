import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_presets.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_render.dart';

void main() {
  // 400×400: left half red, right half blue.
  img.Image source() {
    final im = img.Image(width: 400, height: 400);
    for (final p in im) {
      if (p.x < 200) {
        p.setRgb(220, 20, 20);
      } else {
        p.setRgb(20, 20, 220);
      }
    }
    return im;
  }

  Affine2D mapFor(EditTransform t, int outW, int outH) =>
      outputToSource(t: t, imageW: 400, imageH: 400, aspect: outW / outH, outW: outW, outH: outH);

  test('renders exact size and keeps left/right', () {
    final out = renderPhoto(source(), mapFor(EditTransform.identity, 300, 300), 300, 300);
    expect(out.width, 300);
    expect(out.height, 300);
    expect(out.getPixel(20, 150).r, greaterThan(200));
    expect(out.getPixel(280, 150).b, greaterThan(200));
  });

  test('large shrink is box-filtered (no aliasing), outside is the background', () {
    final out = renderPhoto(source(), mapFor(const EditTransform(scale: 0.5), 40, 40), 40, 40, bgArgb: 0xFF00FF00);
    // Corner is outside the photo → green.
    final corner = out.getPixel(1, 1);
    expect(corner.g, greaterThan(240));
    expect(corner.r, lessThan(15));
    // Centre-left inside the photo → red.
    expect(out.getPixel(14, 20).r, greaterThan(200));
  });

  test('mask replaces the background and tone touches the subject only', () {
    // Subject = left half.
    final alpha = Uint8List(400 * 400);
    for (var y = 0; y < 400; y++) {
      for (var x = 0; x < 200; x++) {
        alpha[y * 400 + x] = 255;
      }
    }
    final out = renderPhoto(
      source(),
      mapFor(EditTransform.identity, 100, 100),
      100,
      100,
      alpha: alpha,
      bgArgb: 0xFFFFFFFF,
      brightness: 0.1,
    );
    final bg = out.getPixel(90, 50);
    expect([bg.r, bg.g, bg.b], [255, 255, 255]);
    final subject = out.getPixel(10, 50);
    expect(subject.r, 220 + 26); // brightened
    expect(subject.g, 20 + 26);
  });

  test('photo job writes JPEG with 300 DPI', () async {
    // renderPhotoInIsolate reads from disk; exercise the encoder path here.
    final out = renderPhoto(source(), mapFor(EditTransform.identity, 413, 531), 413, 531);
    final jpg = withJpegDpi(img.encodeJpg(out, quality: 95), exportDpi);
    expect(jpegDpi(jpg), 300);
    final back = img.decodeJpg(jpg)!;
    expect((back.width, back.height), (413, 531));
  });

  group('sheet', () {
    final photo = withJpegDpi(img.encodeJpg(img.Image(width: 413, height: 531), quality: 90), 300);

    test('4×6 JPEG is 1800×1200 at 300 DPI', () async {
      final layout = layoutSheet(SheetPaper.photo4x6, 35, 45);
      final jpg = await renderSheetJpgInIsolate(SheetJob(photo, layout));
      expect(jpegDpi(jpg), 300);
      final im = img.decodeJpg(jpg)!;
      expect((im.width, im.height), (1800, 1200)); // landscape
      // Margin stays white.
      expect(im.getPixel(5, 5).r, greaterThan(245));
      // A photo (black) sits where the first cell is.
      final c = layout.cells.first;
      final px = mmToPx(c.x + 10), py = mmToPx(c.y + 10);
      expect(im.getPixel(px, py).r, lessThan(20));
    });

    test('A4 PDF has the exact page size', () async {
      final layout = layoutSheet(SheetPaper.a4, 35, 45, count: 6);
      final pdf = await renderSheetPdfInIsolate(SheetJob(photo, layout));
      final text = latin1.decode(pdf);
      expect(text.startsWith('%PDF'), isTrue);
      // 210 × 297 mm = 595.28 × 841.89 pt.
      expect(RegExp(r'/MediaBox\s*\[0 0 595\.2\d* 841\.8\d*\]').hasMatch(text), isTrue);
      // One embedded image, reused for all copies.
      expect(RegExp(r'/Subtype\s*/Image').allMatches(text).length, 1);
    });
  });

  group('presets', () {
    test('ids are unique and every preset has a valid spec', () {
      final ids = photoPresets.map((p) => p.id).toSet();
      expect(ids.length, photoPresets.length);
      for (final p in photoPresets) {
        expect(p.spec.headMinMm, lessThan(p.spec.headMaxMm));
        expect(p.spec.headMaxMm + p.spec.topGap, lessThan(p.spec.heightMm), reason: p.id);
      }
    });

    test('storage key round trip', () {
      for (final p in [photoPresets.first, PhotoPreset.custom(40, 55), PhotoPreset.custom(600, 750, px: true)]) {
        final back = PhotoPreset.fromStorageKey(p.storageKey)!;
        expect(back.id, p.id);
        expect(back.spec, p.spec);
        expect(back.customPx, p.customPx);
      }
      expect(PhotoPreset.fromStorageKey('custom:mm:1:1'), isNull);
      expect(PhotoPreset.fromStorageKey('nope'), isNull);
      expect(PhotoPreset.fromStorageKey(null), isNull);
    });

    test('labels', () {
      expect(photoPresets.firstWhere((p) => p.id == 'pk_passport').sizeLabel, '35 × 45 mm');
      expect(photoPresets.firstWhere((p) => p.id == 'us_passport').sizeLabel, '2 × 2 in');
      expect(PhotoPreset.custom(40.5, 50).sizeLabel, '40.5 × 50 mm');
      expect(PhotoPreset.custom(40.5, 50).fileTag, '40.5x50mm');
    });

    test('search', () {
      final pk = photoPresets.firstWhere((p) => p.id == 'pk_passport');
      expect(presetMatches(pk, 'Pakistan Passport & ID forms', 'pak'), isTrue);
      expect(presetMatches(pk, 'Pakistan', '35x45'), isTrue);
      expect(presetMatches(pk, 'Pakistan', '35 × 45'), isTrue);
      expect(presetMatches(pk, 'Pakistan', 'cnic'), isTrue);
      expect(presetMatches(pk, 'Pakistan', 'canada'), isFalse);
      final us = photoPresets.firstWhere((p) => p.id == 'us_passport');
      expect(presetMatches(us, 'United States', '2x2'), isTrue);
    });
  });
}
