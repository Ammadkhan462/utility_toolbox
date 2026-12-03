import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';

/// The photo inside the preset's frame, drawn with one CustomPainter that
/// repaints straight from [transform] (no widget rebuilds while dragging).
/// With [interactive] it also handles drag, pinch and two-finger rotation;
/// with [showOutside] the part of the photo outside the frame is shown
/// dimmed, like a crop tool.
class PassportFrameView extends StatefulWidget {
  const PassportFrameView({
    super.key,
    required this.spec,
    required this.sourceW,
    required this.sourceH,
    required this.original,
    required this.transform,
    this.cutout,
    this.bgArgb,
    this.tone,
    this.showGuides = false,
    this.showOutside = false,
    this.interactive = false,
    this.compareOriginal = false,
    this.onChanged,
    this.onInteractionStart,
    this.guideTopLabel,
    this.guideChinLabel,
    this.semanticLabel,
    this.accent = const Color(0xFF7C6FFF),
  });

  final PhotoSpec spec;

  /// Size of the working image the transform refers to (the preview
  /// textures may be smaller).
  final int sourceW, sourceH;
  final ui.Image original;

  /// Person cut-out (premultiplied); drawn over [bgArgb] when both are set.
  final ui.Image? cutout;
  final int? bgArgb;

  /// Colour matrix for brightness/contrast; null = unchanged.
  final List<double>? tone;
  final ValueNotifier<EditTransform> transform;
  final bool showGuides, showOutside, interactive;

  /// Shows the untouched original (hold-to-compare).
  final bool compareOriginal;
  final ValueChanged<EditTransform>? onChanged;
  final VoidCallback? onInteractionStart;
  final String? guideTopLabel, guideChinLabel, semanticLabel;
  final Color accent;

  @override
  State<PassportFrameView> createState() => _PassportFrameViewState();
}

class _PassportFrameViewState extends State<PassportFrameView> {
  /// Rotation only starts after the fingers turn this far, so pinching
  /// doesn't tilt the photo by accident.
  static const _rotationDeadZone = 0.08;

  Rect _frame = Rect.zero;
  EditTransform _start = EditTransform.identity;
  ({double x, double y}) _focalStart = (x: 0, y: 0);
  bool _rotating = false;
  double _rotationOffset = 0;

  ({double x, double y}) _toFrame(Offset p) =>
      (x: (p.dx - _frame.left) / _frame.width, y: (p.dy - _frame.top) / _frame.width);

  void _onScaleStart(ScaleStartDetails d) {
    widget.onInteractionStart?.call();
    _start = widget.transform.value;
    _focalStart = _toFrame(d.localFocalPoint);
    _rotating = false;
    _rotationOffset = 0;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_frame.isEmpty) return;
    var rotation = 0.0;
    if (d.pointerCount > 1) {
      if (!_rotating && d.rotation.abs() > _rotationDeadZone) {
        _rotating = true;
        _rotationOffset = d.rotation;
      }
      if (_rotating) rotation = d.rotation - _rotationOffset;
    }
    final next = applyGesture(
      start: _start,
      aspect: widget.spec.aspect,
      focalStart: _focalStart,
      focalNow: _toFrame(d.localFocalPoint),
      scaleDelta: d.scale,
      rotationDelta: rotation,
    );
    widget.onChanged?.call(next);
  }

  void _zoomBy(double factor) {
    HapticFeedback.selectionClick();
    final c = (x: 0.5, y: 0.5 / widget.spec.aspect);
    widget.onChanged?.call(
      applyGesture(
        start: widget.transform.value,
        aspect: widget.spec.aspect,
        focalStart: c,
        focalNow: c,
        scaleDelta: factor,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, c) {
        final pad = widget.showOutside ? 28.0 : 0.0;
        final availW = math.max(1.0, c.maxWidth - 2 * pad);
        final availH = math.max(1.0, c.maxHeight - 2 * pad);
        final aspect = widget.spec.aspect;
        var fw = availW, fh = availW / aspect;
        if (fh > availH) {
          fh = availH;
          fw = availH * aspect;
        }
        final size = Size(c.maxWidth, widget.showOutside ? c.maxHeight : fh);
        _frame = Rect.fromLTWH((size.width - fw) / 2, (size.height - fh) / 2, fw, fh);
        final painter = _FramePainter(
          frame: _frame,
          spec: widget.spec,
          sourceW: widget.sourceW,
          sourceH: widget.sourceH,
          original: widget.original,
          cutout: widget.compareOriginal ? null : widget.cutout,
          bgArgb: widget.compareOriginal ? null : widget.bgArgb,
          tone: widget.compareOriginal ? null : widget.tone,
          transform: widget.transform,
          showGuides: widget.showGuides,
          showOutside: widget.showOutside,
          accent: widget.accent,
          topLabel: widget.guideTopLabel,
          chinLabel: widget.guideChinLabel,
          rtl: rtl,
          textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4),
        );
        Widget child = RepaintBoundary(
          child: CustomPaint(size: size, painter: painter),
        );
        if (widget.interactive) {
          child = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            child: child,
          );
          child = ValueListenableBuilder<EditTransform>(
            valueListenable: widget.transform,
            builder: (context, t, child) => Semantics(
              label: widget.semanticLabel,
              value: '${(t.scale * 100).round()}%',
              increasedValue: '${(t.scale * 110).round()}%',
              decreasedValue: '${(t.scale * 100 / 1.1).round()}%',
              onIncrease: () => _zoomBy(1.1),
              onDecrease: () => _zoomBy(1 / 1.1),
              child: child,
            ),
            child: child,
          );
        } else if (widget.semanticLabel != null) {
          child = Semantics(image: true, label: widget.semanticLabel, child: child);
        }
        return SizedBox(width: size.width, height: size.height, child: child);
      },
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter({
    required this.frame,
    required this.spec,
    required this.sourceW,
    required this.sourceH,
    required this.original,
    required this.cutout,
    required this.bgArgb,
    required this.tone,
    required this.transform,
    required this.showGuides,
    required this.showOutside,
    required this.accent,
    required this.topLabel,
    required this.chinLabel,
    required this.rtl,
    required this.textScaler,
  }) : super(repaint: transform);

  final Rect frame;
  final PhotoSpec spec;
  final int sourceW, sourceH;
  final ui.Image original;
  final ui.Image? cutout;
  final int? bgArgb;
  final List<double>? tone;
  final ValueNotifier<EditTransform> transform;
  final bool showGuides, showOutside;
  final Color accent;
  final String? topLabel, chinLabel;
  final bool rtl;
  final TextScaler textScaler;

  void _drawPhoto(Canvas canvas, ui.Image image, Paint paint) {
    final t = transform.value;
    final fw = frame.width;
    final k = coverScale(sourceW, sourceH, spec.aspect) * fw;
    final center = frame.topLeft + Offset((0.5 + t.dx) * fw, (0.5 / spec.aspect + t.dy) * fw);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(t.rotation);
    canvas.scale(t.scale);
    final dst = Rect.fromCenter(center: Offset.zero, width: sourceW * k, height: sourceH * k);
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    canvas.drawImageRect(image, src, dst, paint);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final replace = cutout != null && bgArgb != null;
    final tonePaint = Paint()..filterQuality = FilterQuality.medium;
    if (tone != null) tonePaint.colorFilter = ColorFilter.matrix(tone!);

    if (showOutside) {
      _drawPhoto(
        canvas,
        original,
        Paint()
          ..filterQuality = FilterQuality.low
          ..color = const Color(0x59000000),
      );
    }

    canvas.save();
    canvas.clipRect(frame);
    canvas.drawRect(frame, Paint()..color = Color(replace ? bgArgb! : 0xFFFFFFFF));
    _drawPhoto(canvas, replace ? cutout! : original, tonePaint);
    if (showGuides) _drawGuides(canvas);
    canvas.restore();

    // Frame edge.
    if (showOutside) {
      canvas.drawRect(
        frame.inflate(1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white,
      );
    } else {
      canvas.drawRect(
        frame,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x33000000),
      );
    }
  }

  void _drawGuides(Canvas canvas) {
    final g = guideFor(spec);
    final f = frame;
    double y(double frac) => f.top + frac * f.height;

    final halo = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..color = const Color(0x66000000);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = Colors.white;
    final zone = Paint()..color = accent.withValues(alpha: 0.16);

    // Chin zone band.
    canvas.drawRect(Rect.fromLTRB(f.left, y(g.chinMin), f.right, y(g.chinMax)), zone);

    // Face oval from the top line to the middle of the chin zone.
    final oval = Rect.fromLTRB(
      f.center.dx - g.faceWidth * f.width / 2,
      y(g.crown),
      f.center.dx + g.faceWidth * f.width / 2,
      y(g.chinMid),
    );
    canvas.drawOval(oval, halo);
    canvas.drawOval(
      oval,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = accent.withValues(alpha: 0.95),
    );

    // Centre line (dashed).
    _dashed(canvas, Offset(f.center.dx, f.top), Offset(f.center.dx, f.bottom), line..strokeWidth = 1, 5, 6);

    // Top of head.
    final top = y(g.crown);
    canvas.drawLine(Offset(f.left, top), Offset(f.right, top), halo);
    canvas.drawLine(Offset(f.left, top), Offset(f.right, top), line..strokeWidth = 1.8);

    // Chin limits.
    for (final v in [g.chinMin, g.chinMax]) {
      final yy = y(v);
      _dashed(canvas, Offset(f.left, yy), Offset(f.right, yy), halo, 8, 6);
      _dashed(canvas, Offset(f.left, yy), Offset(f.right, yy), line..strokeWidth = 1.6, 8, 6);
    }

    if (topLabel != null) _label(canvas, topLabel!, top, above: true);
    if (chinLabel != null) _label(canvas, chinLabel!, y(g.chinMax), above: false);
  }

  void _label(Canvas canvas, String text, double atY, {required bool above}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
      ),
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: frame.width * 0.45);
    const padH = 6.0, padV = 2.0;
    final w = tp.width + padH * 2, h = tp.height + padV * 2;
    final x = rtl ? frame.right - w - 4 : frame.left + 4;
    final yTop = above ? atY - h - 3 : atY + 3;
    final box = RRect.fromRectAndRadius(Rect.fromLTWH(x, yTop, w, h), const Radius.circular(6));
    canvas.drawRRect(box, Paint()..color = const Color(0x99000000));
    tp.paint(canvas, Offset(x + padH, yTop + padV));
  }

  static void _dashed(Canvas canvas, Offset a, Offset b, Paint p, double dash, double gap) {
    final total = (b - a).distance;
    if (total <= 0) return;
    final dir = (b - a) / total;
    for (var d = 0.0; d < total; d += dash + gap) {
      canvas.drawLine(a + dir * d, a + dir * math.min(d + dash, total), p);
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.frame != frame ||
      old.spec != spec ||
      old.original != original ||
      old.cutout != cutout ||
      old.bgArgb != bgArgb ||
      !_listEq(old.tone, tone) ||
      old.showGuides != showGuides ||
      old.showOutside != showOutside ||
      old.topLabel != topLabel ||
      old.chinLabel != chinLabel ||
      old.rtl != rtl ||
      old.accent != accent ||
      old.transform != transform;

  static bool _listEq(List<double>? a, List<double>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
