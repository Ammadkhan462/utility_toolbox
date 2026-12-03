import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_presets.dart';

void main() {
  group('mm → px', () {
    test('common sizes at 300 DPI', () {
      expect(mmToPx(35), 413);
      expect(mmToPx(45), 531);
      expect(mmToPx(50.8), 600); // 2 in
      expect(mmToPx(25.4), 300);
      expect(mmToPx(33), 390);
      expect(mmToPx(48), 567);
      expect(mmToPx(50), 591);
      expect(mmToPx(70), 827);
      expect(mmToPx(101.6), 1200); // 4 in
      expect(mmToPx(152.4), 1800); // 6 in
      expect(mmToPx(210), 2480); // A4
      expect(mmToPx(297), 3508);
    });

    test('other DPI and round trip', () {
      expect(mmToPx(25.4, dpi: 600), 600);
      expect(mmToPx(0), 1);
      expect(pxToMm(600), closeTo(50.8, 1e-9));
      expect(mmToPx(pxToMm(777)), 777);
    });

    test('preset pixel sizes', () {
      const spec = PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 32, headMaxMm: 36);
      expect(spec.widthPx(), 413);
      expect(spec.heightPx(), 531);
      final custom = PhotoPreset.custom(600, 800, px: true);
      expect(custom.spec.widthPx(), 600);
      expect(custom.spec.heightPx(), 800);
      expect(custom.sizeLabel, '600 × 800 px');
    });
  });

  group('head guides', () {
    test('35×45 with 32–36 mm head', () {
      const spec = PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 32, headMaxMm: 36);
      // Free height 45 − 34 = 11 mm, 40% above the head.
      expect(spec.topGap, closeTo(4.4, 1e-9));
      final g = guideFor(spec);
      expect(g.crown, closeTo(4.4 / 45, 1e-9));
      expect(g.chinMin, closeTo((4.4 + 32) / 45, 1e-9));
      expect(g.chinMax, closeTo((4.4 + 36) / 45, 1e-9));
      // Head between the lines is 71–80% of the height.
      expect(g.chinMin - g.crown, closeTo(0.711, 0.001));
      expect(g.chinMax - g.crown, closeTo(0.8, 0.001));
      expect(g.faceWidth, closeTo(34 * 0.72 / 35, 1e-9));
    });

    test('US 2×2 in keeps the eyes 1⅛–1⅜ in from the bottom', () {
      final us = photoPresets.firstWhere((p) => p.id == 'us_passport').spec;
      final g = guideFor(us);
      expect(us.headMinMm, closeTo(25.4, 0.01)); // 1 in
      expect(us.headMaxMm, closeTo(34.9, 0.01)); // 1⅜ in
      // Eyes sit roughly halfway down the head.
      for (final head in [us.headMinMm, us.headMidMm, us.headMaxMm]) {
        final eyeFromBottom = us.heightMm - (g.crown * us.heightMm + head * 0.48);
        expect(eyeFromBottom, inInclusiveRange(28.0, 35.0));
      }
    });

    test('generic sizes get a sensible head share', () {
      final portrait = PhotoSpec.generic(40, 50);
      expect(portrait.headMinMm / 50, closeTo(0.62, 1e-9));
      final square = PhotoSpec.generic(35, 35);
      expect(square.headMaxMm / 35, closeTo(0.66, 1e-9));
    });

    test('every preset fits its guides inside the photo', () {
      for (final p in photoPresets) {
        final g = guideFor(p.spec);
        expect(g.crown, greaterThan(0), reason: p.id);
        expect(g.chinMax, lessThan(1), reason: p.id);
        expect(g.chinMin, lessThan(g.chinMax), reason: p.id);
      }
    });
  });

  group('transform → crop', () {
    test('identity covers a wider photo, centred', () {
      // 4000×3000 landscape into 35×45: height limits → crop 2333×3000.
      final r = cropRectFor(
        t: EditTransform.identity,
        imageW: 4000,
        imageH: 3000,
        aspect: 35 / 45,
        outW: 413,
        outH: 531,
      );
      expect(r.height, closeTo(3000, 0.5));
      expect(r.width, closeTo(3000 * 35 / 45, 0.5));
      expect(r.left, closeTo((4000 - r.width) / 2, 0.5));
      expect(r.top, closeTo(0, 0.5));
    });

    test('identity covers a taller photo, centred', () {
      final r = cropRectFor(t: EditTransform.identity, imageW: 1000, imageH: 3000, aspect: 1, outW: 600, outH: 600);
      expect(r.width, closeTo(1000, 0.5));
      expect(r.height, closeTo(1000, 0.5));
      expect(r.top, closeTo(1000, 0.5));
    });

    test('zoom 2× halves the crop; moving the photo right crops further left', () {
      const aspect = 1.0;
      final zoom = cropRectFor(
        t: const EditTransform(scale: 2),
        imageW: 1000,
        imageH: 1000,
        aspect: aspect,
        outW: 100,
        outH: 100,
      );
      expect(zoom.width, closeTo(500, 0.01));
      expect(zoom.left, closeTo(250, 0.01));
      // Photo moved right by a quarter frame → we see 250 px further left.
      final moved = cropRectFor(
        t: const EditTransform(scale: 2, dx: 0.25),
        imageW: 1000,
        imageH: 1000,
        aspect: aspect,
        outW: 100,
        outH: 100,
      );
      expect(moved.left, closeTo(250 - 125, 0.01));
      expect(moved.top, closeTo(250, 0.01));
    });

    test('rotation keeps the centre and widens the bounding box', () {
      const t = EditTransform(scale: 2, rotation: math.pi / 18);
      final m = outputToSource(t: t, imageW: 1000, imageH: 1000, aspect: 1, outW: 100, outH: 100);
      final c = m.apply(50, 50);
      expect(c.x, closeTo(500, 1e-6));
      expect(c.y, closeTo(500, 1e-6));
      final r = cropRectFor(t: t, imageW: 1000, imageH: 1000, aspect: 1, outW: 100, outH: 100);
      final expected = 500 * (math.cos(math.pi / 18) + math.sin(math.pi / 18));
      expect(r.width, closeTo(expected, 0.01));
      expect(m.footprint, closeTo(5, 1e-9)); // 500 px into 100 px
    });

    test('photo rotated clockwise on screen → source sampled counter-clockwise', () {
      // A screen point to the right of centre comes from a source point
      // rotated back (up-right → right): y must go up in the source.
      const t = EditTransform(rotation: 0.3);
      final m = outputToSource(t: t, imageW: 100, imageH: 100, aspect: 1, outW: 100, outH: 100);
      final p = m.apply(100, 50);
      expect(p.y, lessThan(50));
    });

    test('covers frame check', () {
      expect(coversFrame(t: EditTransform.identity, imageW: 400, imageH: 300, aspect: 35 / 45), isTrue);
      expect(coversFrame(t: const EditTransform(scale: 0.8), imageW: 400, imageH: 300, aspect: 35 / 45), isFalse);
      expect(coversFrame(t: const EditTransform(dx: 0.2), imageW: 300, imageH: 300, aspect: 1), isFalse);
    });

    test('gesture keeps the focal point fixed', () {
      const start = EditTransform(scale: 1.5, dx: 0.1, dy: -0.05);
      const focal = (x: 0.3, y: 0.6);
      final next = applyGesture(
        start: start,
        aspect: 35 / 45,
        focalStart: focal,
        focalNow: focal,
        scaleDelta: 2,
        rotationDelta: 0.1,
      );
      // The source point under the focal before and after must match.
      Offset2 src(EditTransform t) {
        final m = outputToSource(t: t, imageW: 800, imageH: 600, aspect: 35 / 45, outW: 700, outH: 900);
        final p = m.apply(focal.x * 700, focal.y * 700);
        return Offset2(p.x, p.y);
      }

      final a = src(start), b = src(next);
      expect(b.x, closeTo(a.x, 1e-6));
      expect(b.y, closeTo(a.y, 1e-6));
      expect(next.scale, closeTo(3, 1e-9));
      expect(next.rotation, closeTo(0.1, 1e-9));
    });

    test('pan moves by the finger distance', () {
      final next = applyGesture(
        start: EditTransform.identity,
        aspect: 1,
        focalStart: (x: 0.5, y: 0.5),
        focalNow: (x: 0.6, y: 0.45),
      );
      expect(next.dx, closeTo(0.1, 1e-9));
      expect(next.dy, closeTo(-0.05, 1e-9));
    });
  });

  group('auto-fit from a mask', () {
    // Synthetic portrait: elliptical head, neck, wide shoulders.
    Uint8List portrait(int w, int h, {required int crown, required int headH, required int headW, int cx = -1}) {
      final a = Uint8List(w * h);
      final centre = cx < 0 ? w / 2 : cx.toDouble();
      final cy = crown + headH / 2;
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final ex = (x - centre) / (headW / 2), ey = (y - cy) / (headH / 2);
          final head = ex * ex + ey * ey <= 1;
          final neck = y >= cy && y < crown + headH + headH * 0.15 && (x - centre).abs() < headW * 0.3;
          final shoulders = y >= crown + headH + headH * 0.15 && (x - centre).abs() < headW * 1.6;
          if (head || neck || shoulders) a[y * w + x] = 255;
        }
      }
      return a;
    }

    test('finds crown, chin and centre', () {
      const w = 600, h = 800;
      final a = portrait(w, h, crown: 120, headH: 300, headW: 230, cx: 280);
      final e = estimateHead(a, w, h)!;
      expect(e.crownY, closeTo(120, 2));
      expect(e.height, closeTo(300, 15));
      expect(e.centerX, closeTo(280, 3));
    });

    test('no subject → null', () {
      expect(estimateHead(Uint8List(100 * 100), 100, 100), isNull);
    });

    test('fit puts the head on the guides', () {
      const spec = PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 32, headMaxMm: 36);
      const head = HeadEstimate(centerX: 280, crownY: 120, chinY: 420);
      final t = fitHead(spec: spec, imageW: 600, imageH: 800, head: head);
      final outW = spec.widthPx(), outH = spec.heightPx();
      final m = outputToSource(t: t, imageW: 600, imageH: 800, aspect: spec.aspect, outW: outW, outH: outH);
      final g = guideFor(spec);
      final crown = m.apply(outW / 2, g.crown * outH);
      final chin = m.apply(outW / 2, (g.crown + spec.headMidMm / spec.heightMm) * outH);
      expect(crown.x, closeTo(280, 0.5));
      expect(crown.y, closeTo(120, 0.5));
      expect(chin.y, closeTo(420, 0.5));
    });
  });

  group('print sheets', () {
    test('35×45 on 4×6 in: 8 copies, landscape', () {
      final l = layoutSheet(SheetPaper.photo4x6, 35, 45);
      expect(l.landscape, isTrue);
      expect(l.cols, 4);
      expect(l.rows, 2);
      expect(l.count, 8);
      _expectInside(l);
    });

    test('35×45 on A4: 30 copies, portrait', () {
      final l = layoutSheet(SheetPaper.a4, 35, 45);
      expect(l.landscape, isFalse);
      expect(l.cols, 5);
      expect(l.rows, 6);
      expect(l.capacity, 30);
      _expectInside(l);
    });

    test('2×2 in on 4×6 in and A4', () {
      expect(layoutSheet(SheetPaper.photo4x6, 50.8, 50.8).capacity, 2);
      final a4 = layoutSheet(SheetPaper.a4, 50.8, 50.8);
      expect(a4.cols * a4.rows, 15); // 3 × 5
      _expectInside(a4);
    });

    test('other sizes', () {
      expect(layoutSheet(SheetPaper.photo4x6, 50, 70).capacity, 2);
      expect(layoutSheet(SheetPaper.photo4x6, 33, 48).capacity, 4);
      expect(layoutSheet(SheetPaper.photo4x6, 30, 40).capacity, 9);
      expect(layoutSheet(SheetPaper.a4, 20, 30).capacity, 78); // 13 × 6 landscape
    });

    test('chosen count fills row by row and is capped', () {
      final l = layoutSheet(SheetPaper.photo4x6, 35, 45, count: 5);
      expect(l.count, 5);
      expect(l.capacity, 8);
      expect(l.cells[4].y, greaterThan(l.cells[3].y));
      expect(l.cells[4].x, closeTo(l.cells[0].x, 1e-9));
      expect(layoutSheet(SheetPaper.photo4x6, 35, 45, count: 99).count, 8);
    });

    test('photo bigger than the paper → nothing fits', () {
      expect(layoutSheet(SheetPaper.photo4x6, 120, 160).capacity, 0);
    });

    test('grid is centred with the gap between photos', () {
      final l = layoutSheet(SheetPaper.photo4x6, 35, 45);
      final first = l.cells.first, last = l.cells.last;
      expect(first.x, closeTo(l.sheetWidthMm - (last.x + 35), 1e-9));
      expect(first.y, closeTo(l.sheetHeightMm - (last.y + 45), 1e-9));
      expect(l.cells[1].x - l.cells[0].x, closeTo(35 + sheetGapMm, 1e-9));
    });
  });

  group('tone', () {
    test('neutral leaves values alone, matrix matches the LUT', () {
      expect(adjustChannel(37, 0, 1), 37);
      expect(isNeutralTone(0, 1), isTrue);
      for (final (b, c) in [(0.1, 1.2), (-0.2, 0.8), (0.0, 1.3)]) {
        final m = toneMatrix(b, c);
        for (final v in [0, 40, 128, 200, 255]) {
          final viaMatrix = (v * m[0] + m[4]).round().clamp(0, 255);
          expect(adjustChannel(v, b, c), viaMatrix);
        }
      }
    });
  });

  group('JPEG DPI', () {
    test('writes 300 DPI into the JFIF header', () {
      final jpg = img.encodeJpg(img.Image(width: 8, height: 8), quality: 90);
      expect(jpegDpi(jpg), isNull); // image package writes "no units"
      final out = withJpegDpi(jpg, 300);
      expect(jpegDpi(out), 300);
      expect(out.length, jpg.length);
      expect(img.decodeJpg(out)!.width, 8);
    });

    test('ignores non-JFIF data', () {
      final png = img.encodePng(img.Image(width: 2, height: 2));
      expect(identical(withJpegDpi(png, 300), png), isTrue);
    });
  });
}

class Offset2 {
  const Offset2(this.x, this.y);

  final double x, y;
}

void _expectInside(SheetLayout l) {
  final m = l.paper.marginMm;
  for (final c in l.cells) {
    expect(c.x, greaterThanOrEqualTo(m - 1e-9));
    expect(c.y, greaterThanOrEqualTo(m - 1e-9));
    expect(c.x + l.photoWidthMm, lessThanOrEqualTo(l.sheetWidthMm - m + 1e-9));
    expect(c.y + l.photoHeightMm, lessThanOrEqualTo(l.sheetHeightMm - m + 1e-9));
  }
}
