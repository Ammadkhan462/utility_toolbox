// Writes the ID card sheet PDF: both sides at ID-1 size on A4/Letter, with
// rounded card corners, a hairline cut guide and optional captions.
// Pure Dart (pdf + dart:io) — runs in a background isolate.

import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';

/// ID-1 corner radius (ISO/IEC 7810: 3.18 mm).
const double kIdCardCornerMm = 3.18;

class IdCardImage {
  const IdCardImage({required this.path, required this.width, required this.height});

  /// Upright JPEG of one side.
  final String path;
  final int width;
  final int height;
}

/// A caption rendered to pixels on the UI side (any script, shaped and
/// laid out by Flutter), so the PDF needs no fonts.
class IdCardLabelBitmap {
  const IdCardLabelBitmap({required this.rgba, required this.width, required this.height});

  final Uint8List rgba;
  final int width;
  final int height;
}

class IdCardPdfJob {
  const IdCardPdfJob({
    required this.paper,
    required this.mode,
    required this.sides,
    required this.outPath,
    this.labels = const [],
    this.title,
  });

  final PaperMm paper;
  final CardSizeMode mode;
  final List<IdCardImage> sides;

  /// One per side, or empty for no captions.
  final List<IdCardLabelBitmap> labels;
  final String outPath;
  final String? title;
}

/// Label height used for layout, in mm.
const double kIdCardLabelMm = 7;

CardSheetLayout idCardSheetLayout(PaperMm paper, CardSizeMode mode, List<IdCardImage> sides, {required bool labels}) =>
    layoutCards(
      paper: paper,
      portrait: [for (final s in sides) isPortraitImage(s.width, s.height)],
      mode: mode,
      labels: labels,
      labelHeightMm: kIdCardLabelMm,
    );

Future<String> buildIdCardPdf(IdCardPdfJob job) async {
  final doc = PdfDocument();
  if (job.title != null) {
    // Registers itself as the document's info dictionary.
    PdfInfo(doc, title: job.title, creator: 'Toolbox: PDF Scanner & QR', producer: 'Toolbox');
  }
  final paper = job.paper;
  final page = PdfPage(doc, pageFormat: PdfPageFormat(mmToPt(paper.width), mmToPt(paper.height)));
  final g = page.getGraphics();
  final withLabels = job.labels.length == job.sides.length && job.labels.isNotEmpty;
  final layout = idCardSheetLayout(paper, job.mode, job.sides, labels: withLabels);
  final radius = mmToPt(kIdCardCornerMm) * layout.scale;

  for (final (i, side) in job.sides.indexed) {
    final place = layout.cards[i];
    final frame = place.card.toPdf(paper);
    final fitted = fitImageInCard(place.card, side.width / side.height).toPdf(paper);
    final image = PdfImage.jpeg(doc, image: File(side.path).readAsBytesSync());

    g.saveContext();
    g.drawRRect(fitted.left, fitted.bottom, fitted.width, fitted.height, radius, radius);
    g.clipPath();
    g.drawImage(image, fitted.left, fitted.bottom, fitted.width, fitted.height);
    g.restoreContext();

    // Hairline cut guide around the card frame.
    g.saveContext();
    g.setStrokeColor(const PdfColor(0.6, 0.6, 0.6));
    g.setLineWidth(0.5);
    g.drawRRect(frame.left, frame.bottom, frame.width, frame.height, radius, radius);
    g.strokePath();
    g.restoreContext();

    final labelRect = place.label;
    if (withLabels && labelRect != null) {
      final bitmap = job.labels[i];
      final box = labelRect.toPdf(paper);
      final h = box.height * 0.8;
      final w = h * bitmap.width / bitmap.height;
      final label = PdfImage(doc, image: bitmap.rgba, width: bitmap.width, height: bitmap.height);
      g.drawImage(label, frame.left + (frame.width - w) / 2, box.bottom + (box.height - h) / 2, w, h);
    }
  }

  final bytes = await doc.save();
  await File(job.outPath).writeAsBytes(bytes, flush: true);
  return job.outPath;
}
