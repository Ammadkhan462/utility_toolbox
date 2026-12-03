import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_overlay.dart';

Uint8List _solid(int w, int h, int argb) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    px[i * 4] = (argb >> 16) & 0xFF;
    px[i * 4 + 1] = (argb >> 8) & 0xFF;
    px[i * 4 + 2] = argb & 0xFF;
    px[i * 4 + 3] = 0xFF;
  }
  return px;
}

TranslatedUnit _unit(String text, String translation, Rect r, {int lines = 1}) => TranslatedUnit(
  unit: TextUnit(text: text, quad: TextQuad.fromRect(r), lineCount: lines),
  language: 'en',
  translation: translation,
);

void main() {
  const w = 800, h = 600;

  test('translations fit their boxes, colours contrast, unchanged text is not drawn', () async {
    final items = await layoutOverlay(
      units: [
        _unit('EXIT', 'SALIDA', const Rect.fromLTWH(100, 100, 120, 40)),
        _unit('Please keep this door closed', 'Por favor, mantenga esta puerta cerrada en todo momento',
            const Rect.fromLTWH(100, 200, 400, 60), lines: 2),
        _unit('450', '450', const Rect.fromLTWH(100, 300, 60, 30)),
      ],
      rgba: _solid(w, h, 0xFF1B5E20),
      width: w,
      height: h,
      direction: TextDirection.ltr,
    );
    expect(items, hasLength(3));

    for (final item in items.take(2)) {
      expect(item.drawn, isTrue);
      final p = item.painter!;
      expect(p.height, lessThanOrEqualTo(item.box.height + 0.01));
      expect(p.minIntrinsicWidth, lessThanOrEqualTo(item.box.width));
      expect(item.background, const Color(0xFF1B5E20));
      expect(item.foreground, const Color(textLight));
      // Never bigger than the original lettering.
      final size = (p.text! as TextSpan).style!.fontSize!;
      expect(size, lessThanOrEqualTo(maxFontSizeFor(item.data.unit.quad, item.data.unit.lineCount) + 0.01));
    }
    // The long sentence is shrunk below the short sign's size.
    double sizeOf(OverlayItem i) => (i.painter!.text! as TextSpan).style!.fontSize!;
    expect(sizeOf(items[1]), lessThan(sizeOf(items[0])));

    expect(items[2].drawn, isFalse);
    for (final i in items) {
      i.dispose();
    }
  });

  test('text too long for its box grows the box instead of going unreadable', () async {
    final items = await layoutOverlay(
      units: [
        _unit('Hi', 'This is a much longer translation than the box can ever hold at a readable size',
            const Rect.fromLTWH(10, 10, 60, 14)),
      ],
      rgba: _solid(w, h, 0xFFFFFFFF),
      width: w,
      height: h,
      direction: TextDirection.ltr,
    );
    final item = items.single;
    expect(item.foreground, const Color(textDark));
    final size = (item.painter!.text! as TextSpan).style!.fontSize!;
    expect(size, minFontSizeFor(w, h));
    expect(item.box.height, greaterThan(14));
    expect(item.box.bounds.top, greaterThanOrEqualTo(0));
    item.dispose();
  });

  test('RTL targets lay out right-to-left', () async {
    final items = await layoutOverlay(
      units: [_unit('Exit', 'باہر نکلنے کا راستہ', const Rect.fromLTWH(10, 10, 200, 40))],
      rgba: null,
      width: w,
      height: h,
      direction: TextDirection.rtl,
    );
    expect(items.single.painter!.textDirection, TextDirection.rtl);
    expect(items.single.background, const Color(0xFFFFFFFF));
    items.single.dispose();
  });

  test('cancelled layout stops early', () async {
    final items = await layoutOverlay(
      units: [_unit('a b', 'c d', const Rect.fromLTWH(0, 0, 50, 20))],
      rgba: null,
      width: w,
      height: h,
      direction: TextDirection.ltr,
      cancelled: () => true,
    );
    expect(items, isEmpty);
  });

  testWidgets('composite renders at full resolution', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 64, 48), Paint()..color = Colors.white);
      final photo = await recorder.endRecording().toImage(64, 48);
      final items = await layoutOverlay(
        units: [_unit('Hello', 'Hola', const Rect.fromLTWH(8, 8, 40, 16))],
        rgba: _solid(64, 48, 0xFFFFFFFF),
        width: 64,
        height: 48,
        direction: TextDirection.ltr,
      );
      final png = await renderCompositePng(photo, items);
      // PNG signature + IHDR width/height.
      expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      final ihdr = ByteData.sublistView(png, 16, 24);
      expect(ihdr.getUint32(0), 64);
      expect(ihdr.getUint32(4), 48);
      for (final i in items) {
        i.dispose();
      }
      photo.dispose();
    });
  });
}
