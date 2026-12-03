import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;
import 'package:printing/printing.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/features/compress_to_size/logic/image_pipeline.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_search.dart';

// ── Inputs ───────────────────────────────────────────────────────────────

/// A picked photo, already decoded once into a rotation-corrected,
/// alpha-free working JPEG ([basePath]).
class SourceImage {
  const SourceImage({
    required this.path,
    required this.kind,
    required this.bytes,
    required this.basePath,
    required this.width,
    required this.height,
    required this.hadTransparency,
  });

  final String path;
  final FileKind kind;

  /// Size of the original file.
  final int bytes;
  final String basePath;

  /// Pixel size as the user sees it (EXIF rotation applied, capped at
  /// [maxWorkingLongSide]).
  final int width;
  final int height;
  final bool hadTransparency;
}

class SourcePdf {
  const SourcePdf({required this.path, required this.data, required this.pageCount, required this.maxPageAreaSqIn});

  final String path;
  final Uint8List data;
  final int pageCount;
  final double maxPageAreaSqIn;

  int get bytes => data.length;
}

/// The file can't be opened (corrupt, unsupported, unreadable).
class UnreadableFileException implements Exception {
  const UnreadableFileException();
}

class EncryptedPdfException implements Exception {
  const EncryptedPdfException();
}

class EmptyPdfException implements Exception {
  const EmptyPdfException();
}

// ── Outputs ──────────────────────────────────────────────────────────────

class ImageResult {
  const ImageResult({
    required this.source,
    required this.bytes,
    required this.width,
    required this.height,
    required this.fits,
    required this.asIs,
    required this.extension,
    required this.mimeType,
    this.belowMin = false,
  });

  final SourceImage source;
  final Uint8List bytes;
  final int width;
  final int height;

  /// False when the target was out of reach; [bytes] is then the smallest
  /// file we could make.
  final bool fits;

  /// The original was already small enough and is kept unchanged.
  final bool asIs;
  final String extension;
  final String mimeType;

  /// Under the form's minimum size (only with a min–max preset).
  final bool belowMin;
}

class PdfResult {
  const PdfResult({
    required this.file,
    required this.size,
    required this.fits,
    required this.asIs,
    required this.rasterised,
    required this.pageCount,
  });

  final File file;
  final int size;
  final bool fits;
  final bool asIs;

  /// Pages were turned into pictures (text no longer selectable).
  final bool rasterised;
  final int pageCount;
}

enum PdfStage { optimizing, rendering, searching, building }

class PdfProgress {
  const PdfProgress(this.stage, {this.done = 0, this.total = 0});

  final PdfStage stage;
  final int done;
  final int total;

  double? get fraction => total > 0 ? done / total : null;
}

/// Exact pixel size requested for photos.
class ExactSize {
  const ExactSize(this.width, this.height, this.fit);

  final int width;
  final int height;
  final FitMode fit;
}

// ── Engine ───────────────────────────────────────────────────────────────

/// Does the heavy lifting for Compress to Exact Size. Photos are decoded
/// natively (EXIF-aware, subsampled for 50 MP photos, HEIC support) and
/// re-encoded with the native JPEG encoder; Dart (in an isolate) handles
/// transparency, exact dimensions and the fallback. PDFs are first
/// re-saved losslessly, then, only if needed and the user agrees,
/// rasterised page by page.
class CompressEngine {
  CompressEngine(this.workDir);

  static const _maxSignatureSide = 1600;

  /// Private temp folder for this screen; deleted by the screen.
  final Directory workDir;
  int _seq = 0;

  String _tmp(String name) => p.join(workDir.path, '${_seq++}_$name');

  static Future<FileKind> sniff(String path) async {
    try {
      final raf = await File(path).open();
      try {
        final head = await raf.read(1100);
        return sniffKind(head, fileName: p.basename(path));
      } finally {
        await raf.close();
      }
    } catch (_) {
      throw const UnreadableFileException();
    }
  }

  // ── Photos ─────────────────────────────────────────────────────────────

  Future<SourceImage> openImage(String path, FileKind kind) async {
    final int size;
    try {
      size = await File(path).length();
    } catch (_) {
      throw const UnreadableFileException();
    }
    if (size == 0) throw const UnreadableFileException();

    PreparedBase? base;
    if (mayHaveAlpha(kind)) {
      base = await _prepareDart(path);
      base ??= await _prepareNative(path);
    } else {
      base = await _prepareNative(path);
      base ??= await _prepareDart(path);
    }
    if (base == null) throw const UnreadableFileException();
    final basePath = _tmp('base.jpg');
    await File(basePath).writeAsBytes(base.jpeg, flush: true);
    return SourceImage(
      path: path,
      kind: kind,
      bytes: size,
      basePath: basePath,
      width: base.width,
      height: base.height,
      hadTransparency: base.hadTransparency,
    );
  }

  static Future<PreparedBase?> _prepareDart(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      return await compute(prepareBaseInDart, bytes);
    } catch (e) {
      debugPrint('compress_to_size: Dart decode failed: $e');
      return null;
    }
  }

  /// Native, EXIF-aware decode; big photos are subsampled while decoding
  /// and capped at [maxWorkingLongSide].
  static Future<PreparedBase?> _prepareNative(String path) async {
    var sample = 1;
    var minSide = 3072;
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      descriptor.dispose();
      buffer.dispose();
      sample = sampleSizeFor(w, h);
      // The native side scales so the short side reaches `minSide`.
      final capped = capLongSide(w ~/ sample, h ~/ sample);
      minSide = math.max(1, math.min(capped.width, capped.height));
    } catch (_) {}
    try {
      final out = await FlutterImageCompress.compressWithFile(
        path,
        minWidth: minSide,
        minHeight: minSide,
        inSampleSize: sample,
        quality: 95,
        format: CompressFormat.jpeg,
      );
      if (out == null || out.isEmpty) return null;
      final size = jpegSize(out);
      if (size == null) return null;
      return PreparedBase(out, size.width, size.height, hadTransparency: false);
    } catch (e) {
      debugPrint('compress_to_size: native decode failed: $e');
      return null;
    }
  }

  /// Compresses [src] to aim at [targetBytes] and never exceed [maxBytes]
  /// (defaults to [targetBytes]). [minBytes] is a form's lower limit.
  Future<ImageResult> compressImage(
    SourceImage src, {
    required int targetBytes,
    int? maxBytes,
    int? minBytes,
    ExactSize? exact,
    bool cleanSignature = false,
    CancelToken? cancel,
  }) async {
    final max = maxBytes ?? targetBytes;
    final inRange = src.bytes <= max && (minBytes == null || src.bytes >= minBytes);
    if (exact == null && !cleanSignature && inRange && keepAsIsOk(src.kind)) {
      final png = src.kind == FileKind.png;
      return ImageResult(
        source: src,
        bytes: await File(src.path).readAsBytes(),
        width: src.width,
        height: src.height,
        fits: true,
        asIs: true,
        extension: png ? 'png' : 'jpg',
        mimeType: png ? 'image/png' : 'image/jpeg',
      );
    }

    final base = await File(src.basePath).readAsBytes();
    cancel?.throwIfCancelled();
    final ImageOutcome outcome;
    if (exact != null || cleanSignature) {
      outcome = await _inDart(base, src, exact, targetBytes, minBytes: minBytes, clean: cleanSignature);
    } else {
      outcome = await _searchNativeOrDart(base, src, targetBytes, cancel);
    }
    cancel?.throwIfCancelled();
    var bytes = outcome.image.bytes;
    // Plain images (signatures) can stay below a form's minimum even at the
    // best quality: pad the file, not the picture, into the range.
    if (minBytes != null && bytes.length < minBytes) {
      bytes = padJpeg(bytes, math.min(max, math.max(minBytes, targetBytes)));
    }
    final size = bytes.length;
    return ImageResult(
      source: src,
      bytes: bytes,
      width: outcome.image.width,
      height: outcome.image.height,
      fits: size <= max,
      asIs: false,
      extension: 'jpg',
      mimeType: 'image/jpeg',
      belowMin: minBytes != null && size < minBytes,
    );
  }

  Future<ImageOutcome> _searchNativeOrDart(
    Uint8List base,
    SourceImage src,
    int targetBytes,
    CancelToken? cancel,
  ) async {
    try {
      return await _searchNative(base, src.width, src.height, targetBytes, cancel);
    } on SearchCancelled {
      rethrow;
    } catch (e) {
      debugPrint('compress_to_size: native search failed, using Dart: $e');
    }
    return compute(compressImageInDart, DartImageJob(source: base, targetBytes: targetBytes));
  }

  static Future<ImageOutcome> _searchNative(
    Uint8List base,
    int width,
    int height,
    int targetBytes,
    CancelToken? cancel,
  ) async {
    final short = math.min(width, height);
    final result = await searchToTarget<EncodedImage>(
      SearchSpec(targetBytes: targetBytes, minScale: minScaleFor(short)),
      (scale, q) async {
        final s = scaledSize(width, height, scale);
        final full = s.width == width && s.height == height;
        final bytes = await FlutterImageCompress.compressWithList(
          base,
          // A huge minimum means "don't scale".
          minWidth: full ? 1 << 14 : s.width,
          minHeight: full ? 1 << 14 : s.height,
          quality: q,
          autoCorrectionAngle: false,
          format: CompressFormat.jpeg,
        );
        if (bytes.isEmpty) throw StateError('empty native output');
        final real = jpegSize(bytes) ?? s;
        return SearchAttempt(
          scale: scale,
          quality: q,
          size: bytes.length,
          payload: EncodedImage(bytes, real.width, real.height),
        );
      },
      cancel: cancel,
    );
    return ImageOutcome(image: result.best.payload, quality: result.best.quality, fits: result.fits);
  }

  /// Exact pixel size and/or signature clean-up, done in a Dart isolate.
  /// A photo much bigger than needed is first shrunk natively so the Dart
  /// work stays small.
  static Future<ImageOutcome> _inDart(
    Uint8List base,
    SourceImage src,
    ExactSize? exact,
    int targetBytes, {
    int? minBytes,
    bool clean = false,
  }) async {
    var source = base;
    if (exact == null && clean && math.max(src.width, src.height) > _maxSignatureSide) {
      // A signature needs no more than this; keeps the Dart work quick.
      final s = capLongSide(src.width, src.height, max: _maxSignatureSide);
      try {
        final shrunk = await FlutterImageCompress.compressWithList(
          base,
          minWidth: s.width,
          minHeight: s.height,
          quality: 97,
          autoCorrectionAngle: false,
          format: CompressFormat.jpeg,
        );
        if (shrunk.isNotEmpty) source = shrunk;
      } catch (_) {}
    }
    if (exact != null) {
      final need = exact.fit == FitMode.crop
          ? math.max(exact.width / src.width, exact.height / src.height)
          : math.min(exact.width / src.width, exact.height / src.height);
      if (need < 0.5) {
        try {
          final w = (src.width * need * 2).round(), h = (src.height * need * 2).round();
          final shrunk = await FlutterImageCompress.compressWithList(
            base,
            minWidth: math.max(1, w),
            minHeight: math.max(1, h),
            quality: 97,
            autoCorrectionAngle: false,
            format: CompressFormat.jpeg,
          );
          if (shrunk.isNotEmpty) source = shrunk;
        } catch (_) {}
      }
    }
    return compute(
      compressImageInDart,
      DartImageJob(
        source: source,
        targetBytes: targetBytes,
        exactWidth: exact?.width,
        exactHeight: exact?.height,
        fit: exact?.fit ?? FitMode.crop,
        minBytes: minBytes,
        cleanSignature: clean,
      ),
    );
  }

  // ── PDFs ───────────────────────────────────────────────────────────────

  Future<SourcePdf> openPdf(String path) async {
    final Uint8List data;
    try {
      data = await File(path).readAsBytes();
    } catch (_) {
      throw const UnreadableFileException();
    }
    final _PdfInfo info;
    try {
      info = await compute(_inspectPdf, data);
    } catch (_) {
      throw const UnreadableFileException();
    }
    if (info.encrypted) throw const EncryptedPdfException();
    if (info.pageCount == 0) throw const EmptyPdfException();
    return SourcePdf(path: path, data: data, pageCount: info.pageCount, maxPageAreaSqIn: info.maxAreaSqIn);
  }

  /// Compresses [src] to at most [targetBytes].
  ///
  /// [confirmRaster] is asked before pages are turned into pictures; when
  /// it returns false a [SearchCancelled] is thrown.
  Future<PdfResult> compressPdf(
    SourcePdf src, {
    required int targetBytes,
    required Future<bool> Function() confirmRaster,
    required void Function(PdfProgress) onProgress,
    CancelToken? cancel,
  }) async {
    final name = outputBaseName(src.path, targetBytes, fallback: 'document');
    if (src.bytes <= targetBytes) {
      return PdfResult(
        file: File(src.path),
        size: src.bytes,
        fits: true,
        asIs: true,
        rasterised: false,
        pageCount: src.pageCount,
      );
    }

    // 1. Lossless: re-save with best compression and compact structure.
    onProgress(const PdfProgress(PdfStage.optimizing));
    final optimized = await compute(_optimizePdf, src.data);
    cancel?.throwIfCancelled();
    if (optimized != null && optimized.length <= targetBytes) {
      return PdfResult(
        file: await _writeOut(optimized, name),
        size: optimized.length,
        fits: true,
        asIs: false,
        rasterised: false,
        pageCount: src.pageCount,
      );
    }

    // 2. Pages to pictures, only with the user's OK.
    if (!await confirmRaster()) throw const SearchCancelled();
    cancel?.throwIfCancelled();

    final dpi = pdfBaseDpiFor(targetBytes: targetBytes, pageCount: src.pageCount, maxPageAreaSqIn: src.maxPageAreaSqIn);
    final pagesDir = await Directory(_tmp('pages')).create(recursive: true);
    try {
      final pages = await _renderPages(src, dpi, pagesDir, onProgress, cancel);
      final raster = await _rasterSearch(pages, dpi, targetBytes, onProgress, cancel);

      // Keep whichever is smaller when the target is out of reach anyway.
      final fallback = optimized != null && optimized.length < src.bytes ? optimized : null;
      if (!raster.fits && fallback != null && fallback.length <= raster.bytes.length) {
        return PdfResult(
          file: await _writeOut(fallback, name),
          size: fallback.length,
          fits: false,
          asIs: false,
          rasterised: false,
          pageCount: src.pageCount,
        );
      }
      return PdfResult(
        file: await _writeOut(raster.bytes, name),
        size: raster.bytes.length,
        fits: raster.fits,
        asIs: false,
        rasterised: true,
        pageCount: src.pageCount,
      );
    } finally {
      pagesDir.delete(recursive: true).ignore();
    }
  }

  Future<File> _writeOut(Uint8List bytes, String name) async {
    final dir = await Directory(_tmp('out')).create(recursive: true);
    return File(p.join(dir.path, '$name.pdf')).writeAsBytes(bytes, flush: true);
  }

  static Future<List<_RenderedPage>> _renderPages(
    SourcePdf src,
    double dpi,
    Directory dir,
    void Function(PdfProgress) onProgress,
    CancelToken? cancel,
  ) async {
    final pages = <_RenderedPage>[];
    onProgress(PdfProgress(PdfStage.rendering, total: src.pageCount));
    await for (final raster in Printing.raster(src.data, dpi: dpi)) {
      cancel?.throwIfCancelled();
      final png = await raster.toPng();
      final file = File(p.join(dir.path, 'page_${pages.length}.png'));
      await file.writeAsBytes(png, flush: true);
      pages.add(_RenderedPage(file.path, raster.width, raster.height));
      onProgress(PdfProgress(PdfStage.rendering, done: pages.length, total: src.pageCount));
    }
    if (pages.isEmpty) throw const UnreadableFileException();
    return pages;
  }

  static Future<Uint8List> _encodePage(_RenderedPage page, double scale, int quality) async {
    final s = scaledSize(page.width, page.height, scale);
    final full = s.width == page.width && s.height == page.height;
    final out = await FlutterImageCompress.compressWithFile(
      page.path,
      minWidth: full ? 1 << 14 : s.width,
      minHeight: full ? 1 << 14 : s.height,
      quality: quality,
      autoCorrectionAngle: false,
      format: CompressFormat.jpeg,
    );
    if (out == null || out.isEmpty) throw StateError('page encode failed');
    return out;
  }

  /// Searches scale × quality on a sample of pages, then builds the whole
  /// document and, if the estimate was a little off, tightens and rebuilds.
  static Future<({Uint8List bytes, bool fits})> _rasterSearch(
    List<_RenderedPage> pages,
    double dpi,
    int targetBytes,
    void Function(PdfProgress) onProgress,
    CancelToken? cancel,
  ) async {
    final sample = samplePages(pages.length);
    final minScale = math.min(1.0, pdfMinDpi / dpi);
    var tries = 0;
    onProgress(const PdfProgress(PdfStage.searching));
    final found = await searchToTarget<void>(
      SearchSpec(targetBytes: targetBytes, maxQuality: 85, goodQuality: 40, minScale: minScale),
      (scale, q) async {
        final sizes = <int>[];
        for (final i in sample) {
          cancel?.throwIfCancelled();
          sizes.add((await _encodePage(pages[i], scale, q)).length);
        }
        onProgress(PdfProgress(PdfStage.searching, done: ++tries));
        return SearchAttempt(scale: scale, quality: q, size: estimatePdfBytes(sizes, pages.length), payload: null);
      },
      cancel: cancel,
    );

    var scale = found.best.scale, quality = found.best.quality;
    Uint8List? built;
    for (var attempt = 0; attempt < 3; attempt++) {
      final images = <PdfPageImage>[];
      for (var i = 0; i < pages.length; i++) {
        cancel?.throwIfCancelled();
        final page = pages[i];
        images.add(
          PdfPageImage(await _encodePage(page, scale, quality), page.width * 72 / dpi, page.height * 72 / dpi),
        );
        onProgress(PdfProgress(PdfStage.building, done: i + 1, total: pages.length));
      }
      final Uint8List doc = await compute(buildImagePdf, images);
      built = doc;
      if (doc.length <= targetBytes || !found.fits) break;
      // The sample under-estimated: shrink a little more and rebuild.
      final s = scale * math.sqrt(targetBytes / doc.length) * 0.97;
      if (s >= minScale) {
        scale = s;
      } else {
        scale = minScale;
        quality = math.max(10, quality - 10);
      }
    }
    final out = built!;
    return (bytes: out, fits: out.length <= targetBytes);
  }
}

class _RenderedPage {
  const _RenderedPage(this.path, this.width, this.height);

  final String path;
  final int width;
  final int height;
}

class _PdfInfo {
  const _PdfInfo({required this.encrypted, this.pageCount = 0, this.maxAreaSqIn = 0});

  final bool encrypted;
  final int pageCount;
  final double maxAreaSqIn;
}

bool _isPasswordError(Object e) => '$e'.toLowerCase().contains('password');

_PdfInfo _inspectPdf(Uint8List bytes) {
  final sf.PdfDocument doc;
  try {
    doc = sf.PdfDocument(inputBytes: bytes);
  } catch (e) {
    if (_isPasswordError(e)) return const _PdfInfo(encrypted: true);
    rethrow;
  }
  try {
    var maxArea = 0.0;
    final count = doc.pages.count;
    for (var i = 0; i < count; i++) {
      final size = doc.pages[i].size;
      maxArea = math.max(maxArea, (size.width / 72) * (size.height / 72));
    }
    return _PdfInfo(encrypted: false, pageCount: count, maxAreaSqIn: maxArea);
  } finally {
    doc.dispose();
  }
}

/// Lossless re-save: best stream compression, compact cross-reference
/// stream, no incremental update history. Null when Syncfusion can't.
Uint8List? _optimizePdf(Uint8List bytes) {
  try {
    final doc = sf.PdfDocument(inputBytes: bytes)..compressionLevel = sf.PdfCompressionLevel.best;
    doc.fileStructure
      ..incrementalUpdate = false
      ..crossReferenceType = sf.PdfCrossReferenceType.crossReferenceStream;
    final out = Uint8List.fromList(doc.saveSync());
    doc.dispose();
    return out;
  } catch (e) {
    debugPrint('compress_to_size: lossless PDF re-save failed: $e');
    return null;
  }
}
