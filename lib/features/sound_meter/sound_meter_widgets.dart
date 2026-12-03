import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_math.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

// ── Colours ─────────────────────────────────────────────────────────────────

/// Level colours from calm green to red, keyed by dB (used for the gauge
/// sweep, the graph line and the reference band so they always agree).
const _scaleDb = <double>[20, 50, 65, 80, 95, 110];
const _scaleColors = <Color>[
  Color(0xFF1FB85F),
  Color(0xFF1FB85F),
  Color(0xFFF2B705),
  Color(0xFFFF8F00),
  Color(0xFFF4511E),
  Color(0xFFD50000),
];

List<double> get _scaleStops => [for (final d in _scaleDb) gaugeFraction(d)];

Color levelColor(double db) {
  if (db <= _scaleDb.first) return _scaleColors.first;
  for (var i = 1; i < _scaleDb.length; i++) {
    if (db <= _scaleDb[i]) {
      final t = (db - _scaleDb[i - 1]) / (_scaleDb[i] - _scaleDb[i - 1]);
      return Color.lerp(_scaleColors[i - 1], _scaleColors[i], t)!;
    }
  }
  return _scaleColors.last;
}

String bandLabel(AppLocalizations l, NoiseBand band) => switch (band) {
  NoiseBand.faint => l.soundMeterBandFaint,
  NoiseBand.quiet => l.soundMeterBandQuiet,
  NoiseBand.moderate => l.soundMeterBandModerate,
  NoiseBand.loud => l.soundMeterBandLoud,
  NoiseBand.veryLoud => l.soundMeterBandVeryLoud,
  NoiseBand.harmful => l.soundMeterBandHarmful,
};

String formatDb(double? db) => db == null ? '–' : db.round().toString();

// ── Gauge ───────────────────────────────────────────────────────────────────

/// Big arc gauge with the current level in the middle. The arc eases to each
/// new reading (10 per second) so it moves smoothly instead of jumping.
class SoundGauge extends StatelessWidget {
  const SoundGauge({super.key, required this.db, required this.peak, required this.active});

  final double? db;
  final double? peak;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final value = db;
    final band = value == null ? null : bandFor(value);
    final color = value == null ? theme.colorScheme.onSurfaceVariant : levelColor(value);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Semantics(
      label: value == null ? l.soundMeterListening : l.soundMeterLevelLabel(value.round(), bandLabel(l, band!)),
      excludeSemantics: true,
      child: AspectRatio(
        aspectRatio: 1.3,
        child: LayoutBuilder(
          builder: (context, c) {
            return Stack(
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: value == null ? 0 : gaugeFraction(value)),
                      duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 140),
                      curve: Curves.easeOut,
                      builder: (context, f, _) => CustomPaint(
                        painter: _GaugePainter(
                          fraction: f,
                          peak: peak == null ? null : gaugeFraction(peak!),
                          track: theme.colorScheme.onSurface.withValues(alpha: 0.08),
                          ticks: theme.colorScheme.onSurfaceVariant,
                          textDirection: Directionality.of(context),
                          dim: !active,
                        ),
                      ),
                    ),
                  ),
                ),
                // Readout sits in the middle of the arc.
                Positioned(
                  left: 0,
                  right: 0,
                  top: c.maxHeight * 0.24,
                  child: Column(
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              formatDb(value),
                              style: theme.textTheme.displayLarge?.copyWith(
                                fontSize: c.maxWidth * 0.2,
                                fontWeight: FontWeight.w800,
                                height: 1,
                                color: active ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              l.soundMeterUnit,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (band != null)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 250),
                          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 5),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: color.withValues(alpha: 0.5)),
                          ),
                          child: Text(
                            bandLabel(l, band),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({
    required this.fraction,
    required this.peak,
    required this.track,
    required this.ticks,
    required this.textDirection,
    required this.dim,
  });

  final double fraction;
  final double? peak;
  final Color track;
  final Color ticks;
  final TextDirection textDirection;
  final bool dim;

  static const _start = 150 * math.pi / 180;
  static const _sweep = 240 * math.pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.06;
    final radius = math.min(size.width / 2, size.height / 1.5) - stroke / 2 - 2;
    final center = Offset(size.width / 2, radius + stroke / 2 + 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final shader = SweepGradient(
      startAngle: 0,
      endAngle: _sweep,
      colors: _scaleColors,
      stops: _scaleStops,
      transform: const GradientRotation(_start),
    ).createShader(rect);

    // Background track with a faint hint of the colour scale.
    canvas.drawArc(
      rect,
      _start,
      _sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = track,
    );
    canvas.drawArc(
      rect,
      _start,
      _sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..shader = shader
        ..color = Colors.white.withValues(alpha: 0.18),
    );
    // Active part: drawn with a layer so the faint copy above shows only
    // where the level hasn't reached.
    if (fraction > 0.001) {
      canvas.drawArc(
        rect,
        _start,
        _sweep * fraction,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..shader = shader
          ..color = Colors.white.withValues(alpha: dim ? 0.45 : 1),
      );
      // Knob at the tip.
      final a = _start + _sweep * fraction;
      final tip = center + Offset(math.cos(a), math.sin(a)) * radius;
      canvas.drawCircle(tip, stroke * 0.62, Paint()..color = Colors.white);
      canvas.drawCircle(tip, stroke * 0.38, Paint()..color = levelColor(gaugeMinDb + fraction * (gaugeMaxDb - gaugeMinDb)));
    }

    // Peak marker just outside the arc.
    final p = peak;
    if (p != null) {
      final a = _start + _sweep * p;
      final dir = Offset(math.cos(a), math.sin(a));
      final normal = Offset(-dir.dy, dir.dx);
      final base = center + dir * (radius + stroke * 0.75);
      final tipPoint = center + dir * (radius + stroke * 0.3);
      final path = Path()
        ..moveTo(tipPoint.dx, tipPoint.dy)
        ..lineTo(base.dx + normal.dx * stroke * 0.3, base.dy + normal.dy * stroke * 0.3)
        ..lineTo(base.dx - normal.dx * stroke * 0.3, base.dy - normal.dy * stroke * 0.3)
        ..close();
      canvas.drawPath(path, Paint()..color = ticks.withValues(alpha: 0.9));
    }

    // Ticks every 10 dB, labels every 20 dB.
    final tickPaint = Paint()
      ..color = ticks.withValues(alpha: 0.55)
      ..strokeCap = StrokeCap.round;
    final labelStyle = TextStyle(
      color: ticks,
      fontSize: (size.width * 0.034).clamp(10.0, 14.0),
      fontWeight: FontWeight.w600,
    );
    for (var db = gaugeMinDb; db <= gaugeMaxDb + 0.1; db += 10) {
      final f = gaugeFraction(db);
      final a = _start + _sweep * f;
      final dir = Offset(math.cos(a), math.sin(a));
      final major = (db - gaugeMinDb) % 20 == 0;
      final r0 = radius - stroke * 0.9;
      final r1 = r0 - (major ? stroke * 0.55 : stroke * 0.3);
      tickPaint.strokeWidth = major ? 2.2 : 1.4;
      canvas.drawLine(center + dir * r0, center + dir * r1, tickPaint);
      if (major) {
        final tp = TextPainter(
          text: TextSpan(text: db.round().toString(), style: labelStyle),
          textDirection: textDirection,
        )..layout();
        final at = center + dir * (r1 - tp.height * 0.9);
        tp.paint(canvas, at - Offset(tp.width / 2, tp.height / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.fraction != fraction ||
      old.peak != peak ||
      old.track != track ||
      old.ticks != ticks ||
      old.dim != dim ||
      old.textDirection != textDirection;
}

// ── Min / Avg / Max ─────────────────────────────────────────────────────────

class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.label, required this.value, required this.icon});

  final String label;
  final double? value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final v = value;
    return Semantics(
      label: '$label: ${v == null ? '–' : l.soundMeterDbValue(v.round())}',
      excludeSemantics: true,
      child: Column(
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              v == null ? '–' : l.soundMeterDbValue(v.round()),
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                color: v == null ? theme.colorScheme.onSurfaceVariant : levelColor(v),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── 30-second graph ─────────────────────────────────────────────────────────

/// Scrolling level graph, newest on the right. Repaints straight from
/// [repaint] so new readings never rebuild widgets.
class LevelGraph extends StatelessWidget {
  const LevelGraph({super.key, required this.model, required this.repaint});

  final SoundMeterModel model;
  final Listenable repaint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RepaintBoundary(
      child: CustomPaint(
        size: const Size.fromHeight(150),
        painter: _GraphPainter(
          model: model,
          repaint: repaint,
          grid: theme.colorScheme.onSurface.withValues(alpha: 0.08),
          labels: theme.colorScheme.onSurfaceVariant,
          textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
        ),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter({
    required this.model,
    required Listenable repaint,
    required this.grid,
    required this.labels,
    required this.textScaler,
  }) : super(repaint: repaint);

  final SoundMeterModel model;
  final Color grid;
  final Color labels;
  final TextScaler textScaler;

  @override
  void paint(Canvas canvas, Size size) {
    final labelStyle = TextStyle(color: labels, fontSize: 11, fontWeight: FontWeight.w600);
    // Reserve a gutter on the left for the dB labels.
    final probe = TextPainter(
      text: TextSpan(text: '100', style: labelStyle),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    final left = probe.width + 8;
    final plot = Rect.fromLTRB(left, 6, size.width, size.height - 6);

    double yFor(double db) => plot.bottom - gaugeFraction(db) * plot.height;

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final db in const [40.0, 60.0, 80.0, 100.0]) {
      final y = yFor(db);
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: db.round().toString(), style: labelStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      tp.paint(canvas, Offset(left - tp.width - 6, y - tp.height / 2));
    }

    final h = model.history;
    final n = h.length;
    if (n < 2) return;
    final dx = plot.width / (h.capacity - 1);
    final line = Path();
    for (var i = 0; i < n; i++) {
      final x = plot.right - (n - 1 - i) * dx;
      final y = yFor(model.historySpl(i));
      if (i == 0) {
        line.moveTo(x, y);
      } else {
        line.lineTo(x, y);
      }
    }
    final firstX = plot.right - (n - 1) * dx;
    final fill = Path.from(line)
      ..lineTo(plot.right, plot.bottom)
      ..lineTo(firstX, plot.bottom)
      ..close();

    // Vertical colour scale: the line turns orange/red where it is loud.
    LinearGradient scale(double alpha) => LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [for (final c in _scaleColors) c.withValues(alpha: alpha)],
      stops: _scaleStops,
    );
    canvas.save();
    canvas.clipRect(plot);
    canvas.drawPath(fill, Paint()..shader = scale(0.18).createShader(plot));
    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..shader = scale(1).createShader(plot),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GraphPainter old) =>
      old.model != model || old.grid != grid || old.labels != labels || old.textScaler != textScaler;
}

// ── Reference scale ─────────────────────────────────────────────────────────

String referenceLabel(AppLocalizations l, SoundReference r) => switch (r) {
  SoundReference.whisper => l.soundMeterRefWhisper,
  SoundReference.conversation => l.soundMeterRefConversation,
  SoundReference.traffic => l.soundMeterRefTraffic,
  SoundReference.concert => l.soundMeterRefConcert,
};

IconData _referenceIcon(SoundReference r) => switch (r) {
  SoundReference.whisper => Icons.volume_mute_rounded,
  SoundReference.conversation => Icons.forum_rounded,
  SoundReference.traffic => Icons.directions_car_rounded,
  SoundReference.concert => Icons.music_note_rounded,
};

/// Colour band with a "you are here" marker, then everyday sounds with the
/// closest one highlighted.
class ReferenceScale extends StatelessWidget {
  const ReferenceScale({super.key, required this.db});

  final double? db;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    final value = db;
    final nearest = value == null ? null : nearestReference(value);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: SizedBox(
            height: 28,
            child: LayoutBuilder(
              builder: (context, c) {
                final f = value == null ? null : gaugeFraction(value);
                final rtl = Directionality.of(context) == TextDirection.rtl;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      top: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          gradient: LinearGradient(
                            begin: rtl ? Alignment.centerRight : Alignment.centerLeft,
                            end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                            colors: _scaleColors,
                            stops: _scaleStops,
                          ),
                        ),
                      ),
                    ),
                    if (f != null)
                      AnimatedPositioned(
                        duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 140),
                        left: (rtl ? 1 - f : f) * c.maxWidth - 14,
                        top: 0,
                        width: 28,
                        height: 28,
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white,
                            border: Border.all(color: levelColor(value!), width: 5),
                            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25), blurRadius: 6)],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
        for (final r in SoundReference.values)
          _ReferenceRow(
            icon: _referenceIcon(r),
            label: referenceLabel(l, r),
            dbText: l.soundMeterAboutDb(r.db.round()),
            color: levelColor(r.db),
            highlighted: r == nearest,
            hereLabel: l.soundMeterYouAreHere,
            theme: theme,
          ),
      ],
    );
  }
}

class _ReferenceRow extends StatelessWidget {
  const _ReferenceRow({
    required this.icon,
    required this.label,
    required this.dbText,
    required this.color,
    required this.highlighted,
    required this.hereLabel,
    required this.theme,
  });

  final IconData icon;
  final String label;
  final String dbText;
  final Color color;
  final bool highlighted;
  final String hereLabel;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$label, $dbText${highlighted ? ', $hereLabel' : ''}',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsetsDirectional.only(bottom: 6),
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 10),
        constraints: const BoxConstraints(minHeight: 52),
        decoration: BoxDecoration(
          color: highlighted ? color.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: highlighted ? color.withValues(alpha: 0.6) : Colors.transparent, width: 1.5),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: color.withValues(alpha: 0.18), shape: BoxShape.circle),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: highlighted ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                  if (highlighted)
                    Text(
                      hereLabel,
                      style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              dbText,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
