// Pure layout math for the ID Card Scanner: places one or two ID-1 cards
// (85.6 × 54 mm, the size of CNIC, Aadhaar, bank and most driving licence
// cards) on A4 or Letter paper. Millimetres, top-left origin; convert with
// [MmRect.toPdf] for the PDF writer. No Flutter imports.

import 'dart:math' as math;

import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';

/// ISO/IEC 7810 ID-1.
const double kIdCardWidthMm = 85.6;
const double kIdCardHeightMm = 54.0;
const double kIdCardAspect = kIdCardWidthMm / kIdCardHeightMm;

enum CardPaper { a4, letter }

enum CardSizeMode {
  /// Real card size — a printed copy matches the card, like a photocopy.
  actual,

  /// As large as the page width allows (easier to read).
  fitWidth,
}

PaperMm paperFor(CardPaper p) => p == CardPaper.a4 ? kA4Mm : kLetterMm;

class MmRect {
  const MmRect(this.left, this.top, this.width, this.height);

  final double left;
  final double top;
  final double width;
  final double height;

  double get right => left + width;
  double get bottom => top + height;
  double get centerX => left + width / 2;

  /// Same rectangle in PDF points on [paper] (bottom-left origin).
  PdfBox toPdf(PaperMm paper) =>
      PdfBox(mmToPt(left), mmToPt(paper.height - top - height), mmToPt(width), mmToPt(height));

  @override
  String toString() => 'MmRect(l: $left, t: $top, w: $width, h: $height)';
}

class CardPlacement {
  const CardPlacement({required this.card, this.label});

  /// Where the card (its ID-1 frame) goes.
  final MmRect card;

  /// Space for the "Front" / "Back" caption just above the card.
  final MmRect? label;
}

class CardSheetLayout {
  const CardSheetLayout({required this.paper, required this.cards, required this.scale});

  final PaperMm paper;
  final List<CardPlacement> cards;

  /// 1.0 = real size.
  final double scale;
}

/// Lays out [sides] cards (portrait[i] = that side is a vertical card)
/// stacked top to bottom, centred on [paper].
CardSheetLayout layoutCards({
  required PaperMm paper,
  required List<bool> portrait,
  required CardSizeMode mode,
  bool labels = true,
  double marginMm = 15,
  double gapMm = 14,
  double labelHeightMm = 7,
}) {
  if (portrait.isEmpty) return CardSheetLayout(paper: paper, cards: const [], scale: 1);

  final base = [
    for (final p in portrait) p ? (w: kIdCardHeightMm, h: kIdCardWidthMm) : (w: kIdCardWidthMm, h: kIdCardHeightMm),
  ];
  final labelSpace = labels ? labelHeightMm : 0.0;
  final fixedH = labelSpace * base.length + gapMm * (base.length - 1);
  final availW = math.max(1.0, paper.width - 2 * marginMm);
  final availH = math.max(1.0, paper.height - 2 * marginMm - fixedH);
  final maxW = base.map((b) => b.w).reduce(math.max);
  final sumH = base.map((b) => b.h).fold<double>(0, (a, b) => a + b);

  // Fitting both ways keeps a sheet valid even for two portrait cards.
  final fitScale = math.min(availW / maxW, availH / sumH);
  final scale = mode == CardSizeMode.actual ? math.min(1.0, fitScale) : fitScale;

  final totalH = sumH * scale + fixedH;
  var y = (paper.height - totalH) / 2;
  final cards = <CardPlacement>[];
  for (final b in base) {
    MmRect? label;
    if (labels) {
      label = MmRect(marginMm, y, paper.width - 2 * marginMm, labelHeightMm);
      y += labelHeightMm;
    }
    final w = b.w * scale;
    final h = b.h * scale;
    cards.add(CardPlacement(card: MmRect((paper.width - w) / 2, y, w, h), label: label));
    y += h + gapMm;
  }
  return CardSheetLayout(paper: paper, cards: cards, scale: scale);
}

/// A tight sheet holding just the stacked cards at real size — the frame
/// of the "single image" JPG output.
CardSheetLayout stackedCardsSheet({
  required List<bool> portrait,
  bool labels = true,
  double marginMm = 6,
  double gapMm = 8,
  double labelHeightMm = 7,
}) {
  if (portrait.isEmpty) return const CardSheetLayout(paper: PaperMm(1, 1), cards: [], scale: 1);
  final widest = portrait.any((p) => !p) ? kIdCardWidthMm : kIdCardHeightMm;
  final heights = portrait.map((p) => p ? kIdCardWidthMm : kIdCardHeightMm);
  final labelSpace = labels ? labelHeightMm : 0.0;
  final contentH =
      heights.fold<double>(0, (a, b) => a + b) + labelSpace * portrait.length + gapMm * (portrait.length - 1);
  final paper = PaperMm(widest + 2 * marginMm, contentH + 2 * marginMm);
  return layoutCards(
    paper: paper,
    portrait: portrait,
    mode: CardSizeMode.actual,
    labels: labels,
    marginMm: marginMm,
    gapMm: gapMm,
    labelHeightMm: labelHeightMm,
  );
}

/// Where an image of aspect [imageAspect] (width / height) is drawn inside
/// a card frame. A scan that is already close to the frame's shape
/// (within [stretchTolerance]) fills it exactly so printed copies have
/// clean card edges; anything else is fitted without distortion.
MmRect fitImageInCard(MmRect frame, double imageAspect, {double stretchTolerance = 0.08}) {
  if (imageAspect <= 0 || frame.width <= 0 || frame.height <= 0) return frame;
  final frameAspect = frame.width / frame.height;
  if ((imageAspect / frameAspect - 1).abs() <= stretchTolerance) return frame;
  if (imageAspect > frameAspect) {
    final h = frame.width / imageAspect;
    return MmRect(frame.left, frame.top + (frame.height - h) / 2, frame.width, h);
  }
  final w = frame.height * imageAspect;
  return MmRect(frame.left + (frame.width - w) / 2, frame.top, w, frame.height);
}

/// True when a scanned side should get a vertical card frame.
bool isPortraitImage(int width, int height) => height > width * 1.05;
