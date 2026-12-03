import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:utility_toolbox/features/compress_to_size/logic/form_presets.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/image_pipeline.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';

void main() {
  group('form presets', () {
    test('every preset is complete and consistent', () {
      final ids = <String>{};
      for (final p in formPresets) {
        expect(ids.add(p.id), isTrue, reason: 'duplicate ${p.id}');
        expect(p.source, isNotEmpty);
        expect(p.checked, matches(RegExp(r'^\d{4}-\d{2}$')));
        expect(p.maxKb, greaterThan(0));
        if (p.minKb != null) expect(p.minKb, lessThan(p.maxKb));
        expect((p.width == null) == (p.height == null), isTrue, reason: p.id);
        if (p.hasDimensions) {
          expect(p.width, inInclusiveRange(16, maxExactSide));
          expect(p.height, inInclusiveRange(16, maxExactSide));
        }
        // The aim is strictly inside the accepted range, with room for the
        // search's 90–100% window.
        expect(p.accepts(p.searchTargetBytes), isTrue, reason: p.id);
        expect(p.accepts((p.searchTargetBytes * 0.9).floor()), isTrue, reason: p.id);
      }
      for (final c in PresetCountry.values) {
        expect(formPresets.any((p) => p.country == c), isTrue, reason: '$c has no preset');
      }
    });

    test('a min–max range aims for the middle', () {
      final ibps = formPresets.firstWhere((p) => p.id == 'ibps_photo');
      expect(ibps.searchTargetBytes, 35000);
      expect(ibps.rangeLabel, '20–50 KB');
      expect(ibps.accepts(19999), isFalse);
      expect(ibps.accepts(50001), isFalse);
      final ppsc = formPresets.firstWhere((p) => p.id == 'ppsc_photo');
      expect(ppsc.searchTargetBytes, 51000);
      expect(ppsc.rangeLabel, '≤ 60 KB');
    });

    test('search matches exam, kind and country words', () {
      String label(FormPreset p) => '${p.exam} ${p.kind.name}';
      String country(PresetCountry c) => c.name;
      expect(filterPresets('', label: label, countryName: country), formPresets);
      final sig = filterPresets('ibps signature', label: label, countryName: country);
      expect(sig.map((p) => p.id), ['ibps_signature']);
      final bd = filterPresets('bangladesh', label: label, countryName: country);
      expect(bd.every((p) => p.country == PresetCountry.bangladesh), isTrue);
      expect(filterPresets('zzz', label: label, countryName: country), isEmpty);
    });
  });

  group('signature clean-up', () {
    test('grey paper turns white and ink gets darker', () {
      final src = img.Image(width: 120, height: 50)..clear(img.ColorRgb8(178, 175, 170));
      img.fillRect(src, x1: 20, y1: 20, x2: 100, y2: 26, color: img.ColorRgb8(60, 60, 70));
      final out = cleanSignatureImage(src);
      final paper = out.getPixel(5, 5), ink = out.getPixel(50, 23);
      expect(paper.r, 255);
      expect(paper.g, 255);
      expect(paper.b, 255);
      expect(ink.r, lessThan(60));
    });

    test('blue ink stays blue', () {
      final src = img.Image(width: 100, height: 40)..clear(img.ColorRgb8(190, 190, 185));
      img.fillRect(src, x1: 10, y1: 15, x2: 90, y2: 20, color: img.ColorRgb8(40, 50, 150));
      final ink = cleanSignatureImage(src).getPixel(50, 17);
      expect(ink.b, greaterThan(ink.r + 40));
    });

    test('a flat image is left alone', () {
      final flat = img.Image(width: 10, height: 10)..clear(img.ColorRgb8(200, 200, 200));
      expect(cleanSignatureImage(flat).getPixel(5, 5).r, 200);
    });
  });

  test('a preset with a minimum tops up a too-small result', () async {
    // A flat image is tiny even at the best quality.
    final flat = img.encodeJpg(img.Image(width: 300, height: 130)..clear(img.ColorRgb8(240, 240, 240)));
    DartImageJob job({int? min}) =>
        DartImageJob(source: flat, targetBytes: 20000, minBytes: min, exactWidth: 140, exactHeight: 60);
    final plain = await compressImageInDart(job());
    final baseline = plain.image.bytes.length;
    expect(plain.quality, 95);
    final topped = await compressImageInDart(job(min: baseline + 1));
    expect(topped.image.bytes.length, greaterThan(baseline));
    expect(topped.image.bytes.length, lessThanOrEqualTo(20000));
    expect((topped.image.width, topped.image.height), (140, 60));
  });
}
