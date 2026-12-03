import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:printing/printing.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';

/// A rendered page bitmap handed to a widget. The widget owns [image] (a
/// clone) and must dispose it.
class RenderedPage {
  const RenderedPage(this.image, this.tier);

  final ui.Image image;
  final int tier;
}

/// Renders reader pages on demand and keeps a memory-capped LRU of bitmaps.
///
/// * Only pages that widgets ask for are rendered (visible ± a couple).
/// * Requests are batched (each native render call receives the whole PDF,
///   so fewer, bigger calls are cheaper) and the newest requests go first:
///   those are the pages the user is looking at now.
/// * Each page can exist at several zoom tiers; sharper tiers are only
///   rendered for pages on screen while zoomed in.
/// * The cache holds one handle per bitmap; widgets get clones, so evicting
///   never pulls an image out from under a widget that is painting it.
class PageRenderCache {
  PageRenderCache({
    required Uint8List bytes,
    required this.pages,
    required this.pageWidthLogical,
    required this.devicePixelRatio,
    this.maxBytes = 80 * 1024 * 1024,
    int? batchSize,
  }) : _bytes = bytes,
       // Every native render call receives the whole file: with big files,
       // fewer and larger batches are cheaper.
       batchSize = batchSize ?? (bytes.length > 8 * 1024 * 1024 ? 5 : 3);

  final Uint8List _bytes;
  final List<ReaderPageGeom> pages;

  /// Page width on screen at zoom 1, in logical pixels.
  double pageWidthLogical;
  final double devicePixelRatio;
  final int maxBytes;
  final int batchSize;

  final LinkedHashMap<(int, int), ui.Image> _images = LinkedHashMap();
  int _bytesUsed = 0;
  final Map<(int, int), Completer<void>> _waiting = {};
  final List<(int, int)> _queue = [];
  final Set<int> _failed = {};
  bool _running = false;
  bool _disposed = false;

  /// Pages on screen right now; requests closest to them render first.
  (int, int) focus = (0, 0);

  bool hasFailed(int page) => _failed.contains(page);

  /// The sharpest cached bitmap for [page] at or below [tier] (or above, if
  /// that is all there is), as a clone. Marks it recently used.
  RenderedPage? peekBest(int page, int tier) {
    for (var t = tier; t >= 0; t--) {
      final hit = _take((page, t));
      if (hit != null) return RenderedPage(hit, t);
    }
    for (var t = tier + 1; t < readerZoomTiers.length; t++) {
      final hit = _take((page, t));
      if (hit != null) return RenderedPage(hit, t);
    }
    return null;
  }

  ui.Image? _take((int, int) key) {
    final img = _images.remove(key);
    if (img == null) return null;
    _images[key] = img;
    return img.clone();
  }

  /// Renders [page] at [tier] if needed. Returns a clone, or null when the
  /// request was cancelled, the cache disposed, or rendering failed.
  Future<RenderedPage?> load(int page, int tier) async {
    if (_disposed || page < 0 || page >= pages.length) return null;
    final key = (page, tier);
    final hit = _take(key);
    if (hit != null) return RenderedPage(hit, tier);
    final completer = _waiting.putIfAbsent(key, () {
      _queue.add(key);
      return Completer<void>();
    });
    _pump();
    await completer.future;
    if (_disposed) return null;
    final img = _take(key);
    return img == null ? null : RenderedPage(img, tier);
  }

  /// The widget for [page] went off screen before its turn came: skip it.
  void cancel(int page) {
    final drop = _queue.where((k) => k.$1 == page).toList();
    for (final key in drop) {
      _queue.remove(key);
      _waiting.remove(key)?.complete();
    }
  }

  /// Retry pages that failed (e.g. after a memory hiccup).
  void clearFailures() => _failed.clear();

  Future<void> _pump() async {
    if (_running || _disposed) return;
    _running = true;
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final batch = _nextBatch();
        final tier = batch.first.$2;
        final target = targetBitmapWidth(
          pageWidthLogical: pageWidthLogical,
          devicePixelRatio: devicePixelRatio,
          aspect: pages[batch.first.$1].aspect,
          tier: tier,
        );
        final dpi = dpiForWidth(pages[batch.first.$1].visualSize.width, target);
        final pageList = [for (final k in batch) k.$1];
        var i = 0;
        try {
          await for (final raster in Printing.raster(_bytes, pages: pageList, dpi: dpi)) {
            if (i >= batch.length) break;
            final key = batch[i++];
            final image = await raster.toImage();
            if (_disposed) {
              image.dispose();
              break;
            }
            _store(key, image);
            _failed.remove(key.$1);
            _waiting.remove(key)?.complete();
          }
        } catch (e) {
          debugPrint('Reader render failed: $e');
        }
        // Whatever didn't come back failed: let its waiters move on.
        for (var j = i; j < batch.length; j++) {
          _failed.add(batch[j].$1);
        }
        for (final key in batch) {
          _waiting.remove(key)?.complete();
        }
      }
    } finally {
      _running = false;
    }
  }

  int _distance(int page) {
    final (first, last) = focus;
    if (page < first) return first - page;
    if (page > last) return page - last;
    return 0;
  }

  /// The request closest to the pages on screen (newest wins ties), plus
  /// the next closest at the same tier for pages of about the same width
  /// (one DPI fits the whole batch).
  List<(int, int)> _nextBatch() {
    final order = List<int>.generate(_queue.length, (i) => i)
      ..sort((a, b) {
        final d = _distance(_queue[a].$1).compareTo(_distance(_queue[b].$1));
        return d != 0 ? d : b.compareTo(a);
      });
    final first = _queue[order.first];
    final picked = <int>[order.first];
    final width = pages[first.$1].visualSize.width;
    for (final i in order.skip(1)) {
      if (picked.length >= batchSize) break;
      final key = _queue[i];
      if (key.$2 != first.$2) continue;
      final w = pages[key.$1].visualSize.width;
      if ((w - width).abs() > width * 0.05) continue;
      picked.add(i);
    }
    final batch = [for (final i in picked) _queue[i]];
    picked.sort();
    for (final i in picked.reversed) {
      _queue.removeAt(i);
    }
    batch.sort((a, b) => a.$1.compareTo(b.$1));
    return batch;
  }

  static int _sizeOf(ui.Image img) => img.width * img.height * 4;

  void _store((int, int) key, ui.Image image) {
    final old = _images.remove(key);
    if (old != null) {
      _bytesUsed -= _sizeOf(old);
      old.dispose();
    }
    _images[key] = image;
    _bytesUsed += _sizeOf(image);
    // Drop least recently used bitmaps; always keep the newest one.
    while (_bytesUsed > maxBytes && _images.length > 1) {
      final oldest = _images.keys.first;
      final img = _images.remove(oldest)!;
      _bytesUsed -= _sizeOf(img);
      img.dispose();
    }
  }

  /// Frees everything except the base-tier bitmaps (used when zooming out).
  void dropZoomTiers() {
    final keys = _images.keys.where((k) => k.$2 > 0).toList();
    for (final key in keys) {
      final img = _images.remove(key)!;
      _bytesUsed -= _sizeOf(img);
      img.dispose();
    }
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    for (final c in _waiting.values) {
      if (!c.isCompleted) c.complete();
    }
    _waiting.clear();
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    _bytesUsed = 0;
  }
}

/// Renders the first page small, as PNG bytes, for the library thumbnail.
Future<Uint8List?> renderThumbnailPng(Uint8List bytes, ReaderPageGeom first, {int width = 240}) async {
  try {
    final dpi = dpiForWidth(first.visualSize.width, width);
    await for (final raster in Printing.raster(bytes, pages: const [0], dpi: dpi)) {
      return await raster.toPng();
    }
  } catch (e) {
    debugPrint('Reader thumbnail failed: $e');
  }
  return null;
}
