import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';
import 'package:utility_toolbox/features/pdf_reader/services/page_render_cache.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_document.dart';

/// Drives a [ReaderDocumentView] from outside (page pill, fast scroller,
/// search) and reports where the reader is.
class ReaderViewController {
  /// 0-based page the reader is on.
  final ValueNotifier<int> page = ValueNotifier(0);

  /// 0..1 vertical position in the document (for the fast scroller).
  final ValueNotifier<double> fraction = ValueNotifier(0);

  _ReaderDocumentViewState? _view;

  void jumpToPage(int page, {bool animate = false}) => _view?._jumpToPage(page, animate: animate);

  void jumpToFraction(double fraction) => _view?._jumpToFraction(fraction);

  void showHit(SearchHit hit) => _view?._showHit(hit);

  void dispose() {
    page.dispose();
    fraction.dispose();
  }
}

/// The reading surface: every page in one continuous vertical strip, with
/// pinch zoom, double-tap zoom and inertial panning.
///
/// Only pages on screen (± 2) exist as widgets and only those are rendered;
/// bitmaps come from a memory-capped [PageRenderCache]. While zoomed in,
/// visible pages are re-rendered sharper once the gesture ends.
class ReaderDocumentView extends StatefulWidget {
  const ReaderDocumentView({
    super.key,
    required this.document,
    required this.controller,
    required this.theme,
    required this.pageLabel,
    this.initialPage = 0,
    this.hits = const {},
    this.activeHit,
  });

  final ReaderDocument document;
  final ReaderViewController controller;
  final ReaderTheme theme;

  /// Accessibility label for a page ("Page 3 of 12").
  final String Function(int page) pageLabel;
  final int initialPage;

  /// Search matches per page, as page fractions.
  final Map<int, List<Rect>> hits;
  final SearchHit? activeHit;

  @override
  State<ReaderDocumentView> createState() => _ReaderDocumentViewState();
}

class _ReaderDocumentViewState extends State<ReaderDocumentView> with SingleTickerProviderStateMixin {
  static const _maxScale = 6.0;
  static const _doubleTapScale = 2.5;

  final _tc = TransformationController();
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 280))
    ..addListener(_onAnimTick);
  Matrix4Tween? _tween;

  PageRenderCache? _cache;
  ReaderLayout? _layout;
  Size _viewport = Size.zero;
  bool _silent = false;

  int _visFirst = 0, _visLast = -1;
  int _tier = 0;
  Offset? _doubleTapAt;

  late final List<double> _aspects = [for (final p in widget.document.pages) p.aspect];

  @override
  void initState() {
    super.initState();
    widget.controller._view = this;
    _tc.addListener(_onTransform);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cache ??= PageRenderCache(
      bytes: widget.document.bytes,
      pages: widget.document.pages,
      pageWidthLogical: 360,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
  }

  @override
  void didUpdateWidget(ReaderDocumentView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller._view == this) old.controller._view = null;
      widget.controller._view = this;
    }
  }

  @override
  void dispose() {
    if (widget.controller._view == this) widget.controller._view = null;
    _tc.removeListener(_onTransform);
    _tc.dispose();
    _anim.dispose();
    _cache?.dispose();
    super.dispose();
  }

  // ── Geometry ──────────────────────────────────────────────────────────

  double get _scale => _tc.value.getMaxScaleOnAxis();

  double get _contentHeight => math.max(_layout?.totalHeight ?? 0, _viewport.height);

  static Matrix4 _matrix(double s, double tx, double ty) => Matrix4(s, 0, 0, 0, 0, s, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);

  /// Keeps the strip covering the viewport.
  Matrix4 _clamped(double s, double tx, double ty) {
    final minTx = math.min(0.0, _viewport.width - _viewport.width * s);
    final minTy = math.min(0.0, _viewport.height - _contentHeight * s);
    return _matrix(s, tx.clamp(minTx, 0.0), ty.clamp(minTy, 0.0));
  }

  Matrix4 _matrixForPage(int page, double s) {
    final layout = _layout;
    if (layout == null || layout.pageCount == 0) return _matrix(s, 0, 0);
    final p = page.clamp(0, layout.pageCount - 1);
    final tx = _tc.value.getTranslation().x;
    return _clamped(s, tx, -(layout.tops[p] - 6) * s);
  }

  void _setSilently(Matrix4 m) {
    _silent = true;
    _tc.value = m;
    _silent = false;
    _recompute(notify: false);
  }

  // ── Transform tracking ────────────────────────────────────────────────

  void _onTransform() {
    if (_silent) return;
    _recompute(notify: true);
  }

  void _recompute({required bool notify}) {
    final layout = _layout;
    if (layout == null || _viewport.isEmpty) return;
    final s = _scale;
    final ty = _tc.value.getTranslation().y;
    final top = -ty / s;
    final visibleHeight = _viewport.height / s;
    final (first, last) = layout.visibleRange(top, top + visibleHeight);
    final current = layout.currentPage(top, visibleHeight);
    final scrollable = _contentHeight * s - _viewport.height;
    final fraction = scrollable <= 0 ? 0.0 : (-ty / scrollable).clamp(0.0, 1.0);
    if (notify) {
      _publish(current, fraction);
    } else {
      // Called from build: listeners elsewhere in the tree can't rebuild
      // right now, so tell them after this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _publish(current, fraction);
      });
    }
    if (first != _visFirst || last != _visLast) {
      _visFirst = first;
      _visLast = last;
      _cache?.focus = (first, last);
      if (notify && mounted) setState(() {});
    }
  }

  void _publish(int page, double fraction) {
    widget.controller.page.value = page;
    widget.controller.fraction.value = fraction;
  }

  void _updateTier() {
    final tier = zoomTierFor(_scale);
    if (tier == _tier) return;
    if (tier == 0) _cache?.dropZoomTiers();
    setState(() => _tier = tier);
  }

  // ── Navigation ────────────────────────────────────────────────────────

  void _animateTo(Matrix4 target) {
    _tween = Matrix4Tween(begin: _tc.value.clone(), end: target);
    _anim
      ..stop()
      ..reset()
      ..forward().whenComplete(() {
        if (mounted) _updateTier();
      });
  }

  void _onAnimTick() {
    final tween = _tween;
    if (tween == null) return;
    _tc.value = tween.transform(Curves.easeOutCubic.transform(_anim.value));
  }

  void _jumpToPage(int page, {required bool animate}) {
    if (_layout == null) return;
    final target = _matrixForPage(page, _scale);
    if (animate) {
      _animateTo(target);
    } else {
      _anim.stop();
      _tc.value = target;
    }
  }

  void _jumpToFraction(double f) {
    if (_layout == null) return;
    _anim.stop();
    final s = _scale;
    final scrollable = _contentHeight * s - _viewport.height;
    final t = _tc.value.getTranslation();
    _tc.value = _clamped(s, t.x, -f.clamp(0.0, 1.0) * math.max(0.0, scrollable));
  }

  void _showHit(SearchHit hit) {
    final layout = _layout;
    if (layout == null || hit.page < 0 || hit.page >= layout.pageCount) return;
    final s = _scale;
    final page = layout.pageRect(hit.page);
    final box = Rect.fromLTRB(
      page.left + hit.rect.left * page.width,
      page.top + hit.rect.top * page.height,
      page.left + hit.rect.right * page.width,
      page.top + hit.rect.bottom * page.height,
    );
    // Already comfortably on screen: don't move.
    final t = _tc.value.getTranslation();
    final onScreen = Rect.fromLTWH(box.left * s + t.x, box.top * s + t.y, box.width * s, box.height * s);
    final safe = Rect.fromLTWH(0, 72, _viewport.width, math.max(0, _viewport.height - 144));
    if (safe.contains(onScreen.topLeft) && safe.contains(onScreen.bottomRight)) return;
    final tx = s <= 1.01 ? 0.0 : _viewport.width / 2 - box.center.dx * s;
    final ty = _viewport.height * 0.4 - box.center.dy * s;
    _animateTo(_clamped(s, tx, ty));
  }

  void _onDoubleTap() {
    final at = _doubleTapAt ?? _viewport.center(Offset.zero);
    final s = _scale;
    final t = _tc.value.getTranslation();
    if (s > 1.05) {
      // Zoom back out, keeping the same part of the document in view.
      final childY = (_viewport.height / 2 - t.y) / s;
      _animateTo(_clamped(1, 0, _viewport.height / 2 - childY));
    } else {
      final child = Offset((at.dx - t.x) / s, (at.dy - t.y) / s);
      const n = _doubleTapScale;
      _animateTo(_clamped(n, at.dx - child.dx * n, at.dy - child.dy * n));
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final cache = _cache!;
        if (_layout == null || (size.width - _viewport.width).abs() > 0.5) {
          final keep = _layout == null ? widget.initialPage : widget.controller.page.value;
          _viewport = size;
          _layout = ReaderLayout.compute(_aspects, size.width);
          cache.pageWidthLogical = _layout!.pageWidth;
          _tier = 0;
          _setSilently(_matrixForPage(keep, 1));
        } else if (size.height != _viewport.height) {
          _viewport = size;
          final m = _tc.value;
          final t = m.getTranslation();
          _setSilently(_clamped(m.getMaxScaleOnAxis(), t.x, t.y));
        }
        final layout = _layout!;
        final filter = readerColorMatrix(widget.theme);
        final pages = pagesToRender(_visFirst, _visLast, layout.pageCount);

        final current = widget.controller.page.value;
        // Screen-reader scrolling (two-finger swipe) moves a page at a time.
        return Semantics(
          container: true,
          onScrollUp: current < layout.pageCount - 1 ? () => _jumpToPage(current + 1, animate: true) : null,
          onScrollDown: current > 0 ? () => _jumpToPage(current - 1, animate: true) : null,
          child: GestureDetector(
            onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
            onDoubleTap: _onDoubleTap,
            child: InteractiveViewer(
              transformationController: _tc,
              constrained: false,
              minScale: 1,
              maxScale: _maxScale,
              boundaryMargin: EdgeInsets.zero,
              onInteractionStart: (_) => _anim.stop(),
              onInteractionEnd: (_) => _updateTier(),
              child: RepaintBoundary(
                child: SizedBox(
                  width: size.width,
                  height: _contentHeight,
                  child: Stack(
                    children: [
                      for (final p in pages)
                        Positioned.fromRect(
                          key: ValueKey(p),
                          rect: layout.pageRect(p),
                          child: _PageTile(
                            cache: cache,
                            page: p,
                            tier: p >= _visFirst && p <= _visLast ? _tier : 0,
                            filter: filter,
                            paper: readerPaperColor(widget.theme),
                            hits: widget.hits[p] ?? const [],
                            activeHit: widget.activeHit?.page == p ? widget.activeHit!.rect : null,
                            label: widget.pageLabel(p),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PageTile extends StatefulWidget {
  const _PageTile({
    required this.cache,
    required this.page,
    required this.tier,
    required this.filter,
    required this.paper,
    required this.hits,
    required this.activeHit,
    required this.label,
  });

  final PageRenderCache cache;
  final int page;
  final int tier;
  final List<double>? filter;
  final Color paper;
  final List<Rect> hits;
  final Rect? activeHit;
  final String label;

  @override
  State<_PageTile> createState() => _PageTileState();
}

class _PageTileState extends State<_PageTile> {
  RenderedPage? _current;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(_PageTile old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page || old.cache != widget.cache) {
      old.cache.cancel(old.page);
      _current?.image.dispose();
      _current = null;
      _failed = false;
      _fetch();
    } else if (old.tier != widget.tier && (_current == null || _current!.tier < widget.tier)) {
      _fetch();
    }
  }

  void _set(RenderedPage page) {
    _current?.image.dispose();
    _current = page;
    _failed = false;
  }

  Future<void> _fetch() async {
    final request = ++_request;
    final page = widget.page;
    final tier = widget.tier;
    final cache = widget.cache;
    final best = cache.peekBest(page, tier);
    if (best != null) {
      if (_current == null || best.tier >= _current!.tier) {
        _set(best);
      } else {
        best.image.dispose();
      }
      if (best.tier >= tier) return;
    }
    final result = await cache.load(page, tier);
    if (!mounted || request != _request || page != widget.page) {
      result?.image.dispose();
      return;
    }
    if (result == null) {
      if (_current == null && cache.hasFailed(page)) setState(() => _failed = true);
      return;
    }
    setState(() => _set(result));
  }

  void _retry() {
    widget.cache.clearFailures();
    setState(() => _failed = false);
    _fetch();
  }

  @override
  void dispose() {
    _request++;
    widget.cache.cancel(widget.page);
    _current?.image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _current?.image;
    Widget paper = Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.white),
        if (image != null) RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
      ],
    );
    final filter = widget.filter;
    if (filter != null) paper = ColorFiltered(colorFilter: ColorFilter.matrix(filter), child: paper);
    final dark = widget.paper.computeLuminance() < 0.3;

    return Semantics(
      label: widget.label,
      image: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(3),
          boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 6, offset: Offset(0, 2))],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: Stack(
            fit: StackFit.expand,
            children: [
              paper,
              if (image == null && !_failed)
                Center(
                  child: SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: dark ? Colors.white38 : Colors.black26),
                  ),
                ),
              if (_failed)
                Center(
                  child: IconButton(
                    iconSize: 36,
                    tooltip: MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
                    color: dark ? Colors.white54 : Colors.black45,
                    onPressed: _retry,
                    icon: const Icon(Icons.broken_image_outlined),
                  ),
                ),
              if (widget.hits.isNotEmpty) CustomPaint(painter: _HitPainter(widget.hits, widget.activeHit)),
            ],
          ),
        ),
      ),
    );
  }
}

class _HitPainter extends CustomPainter {
  _HitPainter(this.hits, this.active);

  final List<Rect> hits;
  final Rect? active;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = const Color(0x66FFD600);
    final activeFill = Paint()..color = const Color(0x88FF8A00);
    final activeStroke = Paint()
      ..color = const Color(0xFFFF6D00)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final r in hits) {
      final rect = Rect.fromLTRB(
        r.left * size.width,
        r.top * size.height,
        r.right * size.width,
        r.bottom * size.height,
      );
      final rr = RRect.fromRectAndRadius(rect, const Radius.circular(2));
      if (r == active) {
        canvas
          ..drawRRect(rr, activeFill)
          ..drawRRect(rr.inflate(1.5), activeStroke);
      } else {
        canvas.drawRRect(rr, fill);
      }
    }
  }

  @override
  bool shouldRepaint(_HitPainter old) => old.hits != hits || old.active != active;
}
