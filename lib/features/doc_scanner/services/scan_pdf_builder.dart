// Builds the scanner's PDF: one JPEG per page plus an optional invisible
// OCR text layer, so the scan can be searched, selected and copied in any
// PDF reader. Pure Dart (pdf + dart:io) — runs inside Isolate.run.

import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';

/// One recognised line: its text and its box as fractions of the image.
class ScanTextLine {
  const ScanTextLine(this.text, this.box);

  final String text;
  final NormBox box;
}

class ScanPdfPage {
  const ScanPdfPage({required this.imagePath, required this.width, required this.height, this.lines = const []});

  /// Upright JPEG.
  final String imagePath;
  final int width;
  final int height;
  final List<ScanTextLine> lines;
}

class ScanPdfJob {
  const ScanPdfJob({
    required this.pages,
    required this.pageSize,
    required this.outPath,
    this.title,
    this.fontDirs = const ['/system/fonts'],
    this.fontFiles = const [],
    this.compress = true,
  });

  final List<ScanPdfPage> pages;
  final ScanPageSize pageSize;
  final String outPath;
  final String? title;

  /// Folders searched for fallback fonts (non-Latin text).
  final List<String> fontDirs;

  /// Extra font files tried first (tests).
  final List<String> fontFiles;
  final bool compress;
}

class ScanPdfResult {
  const ScanPdfResult({required this.path, required this.textLines, required this.skippedLines});

  final String path;

  /// Lines written to the invisible text layer.
  final int textLines;

  /// Recognised lines that no available font could encode.
  final int skippedLines;
}

/// Builds the PDF described by [job]. A problem in the text layer never
/// fails the export: the PDF is then rebuilt with the images only.
Future<ScanPdfResult> buildScanPdf(ScanPdfJob job) async {
  if (job.pages.any((p) => p.lines.isNotEmpty)) {
    try {
      return await _build(job, withText: true);
    } catch (_) {
      // Fall through: images only.
    }
  }
  return _build(job, withText: false);
}

Future<ScanPdfResult> _build(ScanPdfJob job, {required bool withText}) async {
  final doc = PdfDocument(compress: job.compress);
  if (job.title != null) {
    // Registers itself as the document's info dictionary.
    PdfInfo(doc, title: job.title, creator: 'Toolbox: PDF Scanner & QR', producer: 'Toolbox');
  }
  final fonts = withText ? _FontBook(doc, job) : null;

  for (final page in job.pages) {
    final size = pageSizeFor(job.pageSize, page.width, page.height);
    final pdfPage = PdfPage(doc, pageFormat: PdfPageFormat(size.width, size.height));
    final g = pdfPage.getGraphics();
    final box = fitImageOnPage(
      pageWidth: size.width,
      pageHeight: size.height,
      imageWidth: page.width,
      imageHeight: page.height,
    );
    final image = PdfImage.jpeg(doc, image: File(page.imagePath).readAsBytesSync());
    g.drawImage(image, box.left, box.bottom, box.width, box.height);
    if (fonts != null && page.lines.isNotEmpty) {
      g.saveContext();
      for (final line in page.lines) {
        fonts.draw(g, line, box);
      }
      g.restoreContext();
    }
  }

  final bytes = await doc.save();
  await File(job.outPath).writeAsBytes(bytes, flush: true);
  return ScanPdfResult(path: job.outPath, textLines: fonts?.written ?? 0, skippedLines: fonts?.skipped ?? 0);
}

/// Picks a font per line: built-in Helvetica for Latin-1 text, otherwise a
/// TrueType font found on the phone that covers every character. Fonts are
/// only parsed and embedded (subset) when a line actually needs them.
class _FontBook {
  _FontBook(this.doc, this.job);

  final PdfDocument doc;
  final ScanPdfJob job;

  int written = 0;
  int skipped = 0;

  PdfFont? _helvetica;
  Map<String, String>? _systemFontMap;
  final Map<String, TtfParser?> _parsers = {};
  final Map<String, PdfFont> _embedded = {};

  PdfFont get helvetica => _helvetica ??= PdfFont.helvetica(doc);

  void draw(PdfGraphics g, ScanTextLine line, PdfBox image) {
    final raw = line.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (raw.isEmpty) return;
    try {
      final latin = normalizeForLatin1(raw);
      final PdfFont font;
      final String text;
      if (isLatin1(latin)) {
        font = helvetica;
        text = latin;
      } else {
        final f = _fontCovering(raw);
        if (f == null) {
          skipped++;
          return;
        }
        font = f;
        text = raw;
      }
      final metrics = font.stringMetrics(text);
      final place = placeTextLine(
        box: line.box,
        image: image,
        ascent: font.ascent,
        descent: font.descent,
        advanceEm: metrics.advanceWidth,
      );
      if (place == null) return;
      g.drawString(
        font,
        place.fontSize,
        text,
        place.x,
        place.baseline,
        scale: place.hScale,
        mode: PdfTextRenderingMode.invisible,
      );
      written++;
    } catch (_) {
      skipped++;
    }
  }

  PdfFont? _fontCovering(String text) {
    final runes = text.runes.where((r) => r != 0x20).toList();
    final script = scriptOf(text);
    final system = _listSystemFonts();
    final candidates = [...job.fontFiles, for (final name in fontCandidates(script, system.keys)) system[name]!];
    for (final path in candidates) {
      final parser = _parser(path);
      if (parser == null) continue;
      if (!runes.every(parser.charToGlyphIndexMap.containsKey)) continue;
      return _embedded[path] ??= PdfTtfFont(doc, parser.bytes);
    }
    return null;
  }

  /// File name → full path for every font in [ScanPdfJob.fontDirs].
  Map<String, String> _listSystemFonts() {
    final cached = _systemFontMap;
    if (cached != null) return cached;
    final map = <String, String>{};
    for (final dir in job.fontDirs) {
      try {
        for (final entity in Directory(dir).listSync(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          map.putIfAbsent(name, () => entity.path);
        }
      } catch (_) {}
    }
    return _systemFontMap = map;
  }

  TtfParser? _parser(String path) {
    if (_parsers.containsKey(path)) return _parsers[path];
    TtfParser? parser;
    try {
      final file = File(path);
      final raf = file.openSync();
      final header = raf.readSync(4);
      raf.closeSync();
      if (isTrueTypeHeader(header)) {
        final bytes = file.readAsBytesSync();
        final candidate = TtfParser(ByteData.sublistView(bytes));
        // PdfTtfFont only writes Unicode (Type0) fonts for TrueType outlines.
        if (candidate.unicode && candidate.charToGlyphIndexMap.isNotEmpty) parser = candidate;
      }
    } catch (_) {
      parser = null;
    }
    return _parsers[path] = parser;
  }
}
