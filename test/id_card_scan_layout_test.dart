import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';

void main() {
  test('ID-1 card in points', () {
    expect(mmToPt(kIdCardWidthMm), closeTo(242.65, 0.01));
    expect(mmToPt(kIdCardHeightMm), closeTo(153.07, 0.01));
  });

  group('actual size on A4', () {
    final layout = layoutCards(
      paper: kA4Mm,
      portrait: const [false, false],
      mode: CardSizeMode.actual,
      labels: true,
      gapMm: 14,
      labelHeightMm: 7,
    );

    test('cards keep their real size', () {
      expect(layout.scale, 1);
      for (final c in layout.cards) {
        expect(c.card.width, closeTo(85.6, 1e-9));
        expect(c.card.height, closeTo(54, 1e-9));
      }
    });

    test('cards are centred horizontally and the group vertically', () {
      final front = layout.cards[0], back = layout.cards[1];
      expect(front.card.left, closeTo((210 - 85.6) / 2, 1e-9));
      expect(front.card.centerX, closeTo(105, 1e-9));
      // Group: 2 labels (7) + 2 cards (54) + gap (14) = 136 mm.
      final groupTop = front.label!.top;
      final groupBottom = back.card.bottom;
      expect(groupBottom - groupTop, closeTo(136, 1e-9));
      expect(groupTop, closeTo((297 - 136) / 2, 1e-9));
      expect(back.label!.top, closeTo(front.card.bottom + 14, 1e-9));
      expect(back.card.top, closeTo(back.label!.bottom, 1e-9));
    });

    test('converts to PDF points with a bottom-left origin', () {
      final box = layout.cards[0].card.toPdf(kA4Mm);
      expect(box.left, closeTo(mmToPt(62.2), 1e-6));
      expect(box.width, closeTo(mmToPt(85.6), 1e-6));
      expect(box.bottom, closeTo(mmToPt(297 - layout.cards[0].card.bottom), 1e-6));
      expect(box.top, closeTo(mmToPt(297 - layout.cards[0].card.top), 1e-6));
    });
  });

  test('actual size on Letter is centred too', () {
    final layout = layoutCards(
      paper: kLetterMm,
      portrait: const [false, false],
      mode: CardSizeMode.actual,
      labels: false,
    );
    final c = layout.cards[0].card;
    expect(c.width, closeTo(85.6, 1e-9));
    expect(c.centerX, closeTo(215.9 / 2, 1e-9));
    expect(layout.cards[0].label, isNull);
    final total = layout.cards[1].card.bottom - c.top;
    expect(c.top, closeTo((279.4 - total) / 2, 1e-9));
  });

  test('fit width fills the printable width when it fits the height', () {
    final layout = layoutCards(paper: kA4Mm, portrait: const [false, false], mode: CardSizeMode.fitWidth, marginMm: 15);
    expect(layout.cards[0].card.width, closeTo(180, 1e-9));
    expect(layout.cards[0].card.height, closeTo(180 / kIdCardAspect, 1e-9));
    expect(layout.cards[1].card.bottom, lessThanOrEqualTo(297 - 15 + 1e-9));
  });

  test('fit width shrinks to the page height for tall content', () {
    final layout = layoutCards(paper: kA4Mm, portrait: const [true, true], mode: CardSizeMode.fitWidth, marginMm: 15);
    final last = layout.cards.last.card;
    expect(layout.cards.first.label!.top, greaterThanOrEqualTo(15 - 1e-9));
    expect(last.bottom, lessThanOrEqualTo(297 - 15 + 1e-9));
    // Portrait cards keep the ID-1 aspect.
    expect(last.height / last.width, closeTo(kIdCardAspect, 1e-9));
  });

  test('a single side is centred on the page', () {
    final layout = layoutCards(paper: kA4Mm, portrait: const [false], mode: CardSizeMode.actual, labels: false);
    expect(layout.cards, hasLength(1));
    expect(layout.cards[0].card.top, closeTo((297 - 54) / 2, 1e-9));
  });

  test('stacked sheet wraps the cards tightly at real size', () {
    final sheet = stackedCardsSheet(
      portrait: const [false, false],
      labels: true,
      marginMm: 6,
      gapMm: 8,
      labelHeightMm: 7,
    );
    expect(sheet.scale, 1);
    expect(sheet.paper.width, closeTo(85.6 + 12, 1e-9));
    expect(sheet.paper.height, closeTo(54 * 2 + 7 * 2 + 8 + 12, 1e-9));
    expect(sheet.cards[0].label!.top, closeTo(6, 1e-9));
    expect(sheet.cards[1].card.bottom, closeTo(sheet.paper.height - 6, 1e-9));
  });

  group('image inside the card frame', () {
    const frame = MmRect(10, 20, 85.6, 54);

    test('close aspect fills the frame', () {
      final r = fitImageInCard(frame, 1.55);
      expect(r.width, frame.width);
      expect(r.height, frame.height);
    });

    test('very different aspect is letterboxed without distortion', () {
      final r = fitImageInCard(frame, 1.0);
      expect(r.height, closeTo(54, 1e-9));
      expect(r.width, closeTo(54, 1e-9));
      expect(r.left, closeTo(10 + (85.6 - 54) / 2, 1e-9));
    });

    test('wide image is centred vertically', () {
      final r = fitImageInCard(frame, 3.0);
      expect(r.width, closeTo(85.6, 1e-9));
      expect(r.top + r.height / 2, closeTo(20 + 27, 1e-9));
    });
  });

  test('portrait detection', () {
    expect(isPortraitImage(540, 856), isTrue);
    expect(isPortraitImage(856, 540), isFalse);
    expect(isPortraitImage(600, 620), isFalse);
  });
}
