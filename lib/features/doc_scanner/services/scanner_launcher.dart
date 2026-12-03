import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:path/path.dart' as p;

/// Why the Google scanner UI could not be used.
enum ScanFailure { androidOnly, playServices, failed }

class ScanLaunchException implements Exception {
  const ScanLaunchException(this.failure, [this.details = '']);

  final ScanFailure failure;
  final String details;

  @override
  String toString() => 'ScanLaunchException($failure, $details)';
}

/// Opens Google's ML Kit document scanner (auto edges, perspective fix,
/// filters, gallery import) and moves the page images it returns into
/// [into], which the caller owns, so they outlive the scanner's cache.
///
/// Returns the page image paths in order, or null when the user backs
/// out. Throws [ScanLaunchException] when the scanner can't run.
class ScannerLauncher {
  ScannerLauncher._();

  static int _counter = 0;

  /// Throws [ScanLaunchException] when the scanner can't run here at all,
  /// before any work is done.
  static void checkSupported() {
    if (!Platform.isAndroid) throw const ScanLaunchException(ScanFailure.androidOnly);
  }

  static Future<List<String>?> scan({required Directory into, int pageLimit = 100, bool galleryImport = true}) async {
    checkSupported();
    final scanner = DocumentScanner(
      options: DocumentScannerOptions(
        documentFormats: const {DocumentFormat.jpeg},
        pageLimit: pageLimit.clamp(1, 100),
        mode: ScannerMode.full,
        isGalleryImport: galleryImport,
      ),
    );
    try {
      final result = await scanner.scanDocument();
      final images = result.images ?? const <String>[];
      if (images.isEmpty) return null;
      await into.create(recursive: true);
      final out = <String>[];
      for (final uri in images) {
        out.add(await _adopt(_toPath(uri), into));
      }
      return out;
    } on PlatformException catch (e) {
      // Backing out of the scanner UI is not an error.
      final text = '${e.code} ${e.message}'.toLowerCase();
      if (text.contains('cancel')) return null;
      throw ScanLaunchException(ScanFailure.playServices, e.message ?? e.code);
    } on ScanLaunchException {
      rethrow;
    } catch (e) {
      debugPrint('Document scanner failed: $e');
      throw const ScanLaunchException(ScanFailure.failed);
    } finally {
      scanner.close().ignore();
    }
  }

  static String _toPath(String uriOrPath) =>
      uriOrPath.startsWith('file://') ? Uri.parse(uriOrPath).toFilePath() : uriOrPath;

  /// Moves (or copies, across file systems) a scanner image into [dir].
  static Future<String> _adopt(String source, Directory dir) async {
    final target = p.join(dir.path, 'page_${DateTime.now().microsecondsSinceEpoch}_${_counter++}.jpg');
    try {
      return (await File(source).rename(target)).path;
    } catch (_) {
      return (await File(source).copy(target)).path;
    }
  }
}
