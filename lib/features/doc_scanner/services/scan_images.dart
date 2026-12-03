import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';

/// A page image ready to embed: upright, sized and compressed.
class PreparedImage {
  const PreparedImage(this.path, this.width, this.height);

  final String path;
  final int width;
  final int height;
}

/// Native (off the UI thread) rotate + shrink + JPEG re-encode helpers.
class ScanImages {
  ScanImages._();

  /// Pixel size from the file header — no full decode.
  static Future<({int width, int height})> sizeOf(String path) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(path);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final size = (width: descriptor.width, height: descriptor.height);
      descriptor.dispose();
      return size;
    } finally {
      buffer.dispose();
    }
  }

  /// Rotates [source] by [turns] quarter turns clockwise, shrinks it so its
  /// long side is at most [maxLongSide] and writes a JPEG to [outPath].
  ///
  /// When nothing needs to change and [reuseOriginal] is set, the source
  /// file is returned as is (no quality loss, no work).
  static Future<PreparedImage> prepare({
    required String source,
    required String outPath,
    int turns = 0,
    int? maxLongSide,
    int quality = 85,
    bool reuseOriginal = false,
  }) async {
    final src = await sizeOf(source);
    final target = downscaleTarget(src.width, src.height, maxLongSide);
    final unchanged = turns % 4 == 0 && target.width == src.width && target.height == src.height;
    if (unchanged && reuseOriginal) return PreparedImage(source, src.width, src.height);

    // The plugin scales first (never up) and then rotates, so the target is
    // given in the source orientation.
    final out = await FlutterImageCompress.compressAndGetFile(
      source,
      outPath,
      minWidth: target.width,
      minHeight: target.height,
      quality: quality,
      rotate: (turns % 4) * 90,
      format: CompressFormat.jpeg,
      keepExif: false,
    );
    if (out == null) {
      if (turns % 4 == 0) return PreparedImage(source, src.width, src.height);
      throw StateError('Could not rotate $source');
    }
    final size = await sizeOf(out.path);
    return PreparedImage(out.path, size.width, size.height);
  }

  /// Deletes [file] quietly.
  static void tryDelete(String path) {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }
}
