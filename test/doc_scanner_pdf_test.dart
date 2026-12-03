import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_pdf_builder.dart';

String _jpeg(Directory dir, String name, int w, int h) {
  final image = img.Image(width: w, height: h)..clear(img.ColorRgb8(255, 255, 255));
  final path = '${dir.path}/$name.jpg';
  File(path).writeAsBytesSync(img.encodeJpg(image, quality: 70));
  return path;
}

String _text(List<int> bytes) {
  final doc = sf.PdfDocument(inputBytes: bytes);
  final text = sf.PdfTextExtractor(doc).extractText();
  doc.dispose();
  return text;
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('scan_pdf_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('builds one page per image with the requested page size', () async {
    final a = _jpeg(dir, 'a', 300, 420);
    final b = _jpeg(dir, 'b', 420, 300);
    final result = await buildScanPdf(
      ScanPdfJob(
        pages: [
          ScanPdfPage(imagePath: a, width: 300, height: 420),
          ScanPdfPage(imagePath: b, width: 420, height: 300),
        ],
        pageSize: ScanPageSize.a4,
        outPath: '${dir.path}/out.pdf',
        title: 'Scan test',
        fontDirs: const [],
      ),
    );
    final doc = sf.PdfDocument(inputBytes: File(result.path).readAsBytesSync());
    expect(doc.pages.count, 2);
    expect(doc.pages[0].size.width, closeTo(595.28, 0.5));
    expect(doc.pages[0].size.height, closeTo(841.89, 0.5));
    // Landscape scan → landscape page.
    expect(doc.pages[1].size.width, closeTo(841.89, 0.5));
    doc.dispose();
    expect(result.textLines, 0);
  });

  test('adds an invisible, searchable text layer at the OCR boxes', () async {
    final a = _jpeg(dir, 'a', 400, 560);
    final result = await buildScanPdf(
      ScanPdfJob(
        pages: [
          ScanPdfPage(
            imagePath: a,
            width: 400,
            height: 560,
            lines: const [
              ScanTextLine('Invoice number 1234', NormBox(0.1, 0.1, 0.6, 0.04)),
              ScanTextLine('It’s “paid” – thank you', NormBox(0.1, 0.2, 0.7, 0.04)),
              // No font for this on the test machine → skipped, not fatal.
              ScanTextLine('नमस्ते दुनिया', NormBox(0.1, 0.3, 0.5, 0.04)),
            ],
          ),
        ],
        pageSize: ScanPageSize.fit,
        outPath: '${dir.path}/text.pdf',
        fontDirs: const [],
      ),
    );
    expect(result.textLines, 2);
    expect(result.skippedLines, 1);
    final bytes = File(result.path).readAsBytesSync();
    final text = _text(bytes);
    expect(text, contains('Invoice number 1234'));
    expect(text, contains('paid'));

    // The words sit where the OCR found them (top of the page).
    final doc = sf.PdfDocument(inputBytes: bytes);
    final lines = sf.PdfTextExtractor(doc).extractTextLines();
    final invoice = lines.firstWhere((l) => l.text.contains('Invoice'));
    final page = doc.pages[0].size;
    final Rect bounds = invoice.bounds;
    expect(bounds.left / page.width, closeTo(0.1, 0.03));
    expect(bounds.top / page.height, closeTo(0.1, 0.04));
    doc.dispose();
  });

  test('embeds a TrueType font for non-Latin text when one is available', () async {
    const nirmala = r'C:\Windows\Fonts\NIRMALA.TTF';
    if (!File(nirmala).existsSync()) {
      markTestSkipped('No Devanagari TrueType font on this machine');
      return;
    }
    final a = _jpeg(dir, 'a', 400, 560);
    final result = await buildScanPdf(
      ScanPdfJob(
        pages: [
          ScanPdfPage(
            imagePath: a,
            width: 400,
            height: 560,
            lines: const [ScanTextLine('नमस्ते दुनिया', NormBox(0.1, 0.3, 0.5, 0.04))],
          ),
        ],
        pageSize: ScanPageSize.a4,
        outPath: '${dir.path}/deva.pdf',
        fontDirs: const [],
        fontFiles: const [nirmala],
      ),
    );
    expect(result.textLines, 1);
    expect(File(result.path).lengthSync(), greaterThan(0));
  });
}
