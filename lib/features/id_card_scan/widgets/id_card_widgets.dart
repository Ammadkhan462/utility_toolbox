import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:utility_toolbox/core/theme/app_colors.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';
import 'package:utility_toolbox/features/id_card_scan/services/id_card_pdf.dart';

enum CardSide { front, back }

/// Stylised ID card drawing used as the empty-slot placeholder and in the
/// intro: a photo and text lines on the front, stripe and code on the back.
class IdCardArt extends StatelessWidget {
  const IdCardArt({super.key, required this.color, this.back = false});

  final Color color;
  final bool back;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: kIdCardAspect,
      child: CustomPaint(painter: _CardArtPainter(color, back, Directionality.of(context))),
    );
  }
}

class _CardArtPainter extends CustomPainter {
  _CardArtPainter(this.color, this.back, this.direction);

  final Color color;
  final bool back;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final rtl = direction == TextDirection.rtl;
    // Mirror for RTL so the "photo" sits at the reading start.
    Rect r(double l, double t, double rw, double rh) =>
        Rect.fromLTWH(rtl ? w - (l + rw) * w : l * w, t * h, rw * w, rh * h);
    final card = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(w * 0.06));
    canvas.drawRRect(card, Paint()..color = color.withValues(alpha: 0.10));
    canvas.drawRRect(
      card.deflate(0.75),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 0.55),
    );
    final soft = Paint()..color = color.withValues(alpha: 0.28);
    final strong = Paint()..color = color.withValues(alpha: 0.5);
    RRect bar(Rect rect) => RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));

    if (!back) {
      // Header band, photo with a person, text lines.
      canvas.drawRRect(bar(r(0.07, 0.1, 0.55, 0.08)), strong);
      final photo = r(0.07, 0.28, 0.26, 0.56);
      canvas.drawRRect(RRect.fromRectAndRadius(photo, Radius.circular(w * 0.025)), soft);
      final head = Offset(photo.center.dx, photo.top + photo.height * 0.38);
      canvas.drawCircle(head, photo.width * 0.2, strong);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(
            photo.left + photo.width * 0.16,
            photo.top + photo.height * 0.66,
            photo.width * 0.68,
            photo.height * 0.34,
          ),
          topLeft: Radius.circular(photo.width * 0.3),
          topRight: Radius.circular(photo.width * 0.3),
        ),
        strong,
      );
      canvas.drawRRect(bar(r(0.4, 0.32, 0.48, 0.07)), soft);
      canvas.drawRRect(bar(r(0.4, 0.47, 0.38, 0.07)), soft);
      canvas.drawRRect(bar(r(0.4, 0.62, 0.44, 0.07)), soft);
      canvas.drawRRect(bar(r(0.4, 0.77, 0.26, 0.07)), soft);
    } else {
      // Stripe, text lines and a code block.
      canvas.drawRect(r(0, 0.12, 1, 0.16), strong);
      canvas.drawRRect(bar(r(0.07, 0.42, 0.5, 0.07)), soft);
      canvas.drawRRect(bar(r(0.07, 0.56, 0.42, 0.07)), soft);
      canvas.drawRRect(bar(r(0.07, 0.7, 0.34, 0.07)), soft);
      final code = r(0.68, 0.4, 0.24, 0.24 * w / h);
      final cell = code.width / 5;
      for (var y = 0; y < 5; y++) {
        for (var x = 0; x < 5; x++) {
          if ((x * 7 + y * 3 + x * y) % 3 == 0 || x == 0 && y == 0) {
            canvas.drawRect(Rect.fromLTWH(code.left + x * cell, code.top + y * cell, cell * 0.9, cell * 0.9), strong);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CardArtPainter old) => old.color != color || old.back != back || old.direction != direction;
}

class IdCardSlotAction {
  const IdCardSlotAction(this.icon, this.label, this.onTap);

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// One capture step: numbered header, card-shaped frame (placeholder or
/// the scan) and small actions under it.
class IdCardSlot extends StatelessWidget {
  const IdCardSlot({
    super.key,
    required this.side,
    required this.accent,
    required this.title,
    required this.step,
    required this.emptyLabel,
    required this.onCapture,
    this.stepLabel,
    this.imagePath,
    this.turns = 0,
    this.imageSize,
    this.active = false,
    this.busy = false,
    this.enabled = true,
    this.actions = const [],
  });

  final CardSide side;
  final Color accent;
  final String title;
  final int step;
  final String? stepLabel;
  final String emptyLabel;
  final String? imagePath;
  final int turns;
  final ({int width, int height})? imageSize;
  final bool active;
  final bool busy;
  final bool enabled;
  final VoidCallback onCapture;
  final List<IdCardSlotAction> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final done = imagePath != null;
    final success = isDark ? AppColors.accentTeal : const Color(0xFF1FA971);

    final frame = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      decoration: BoxDecoration(
        color: done
            ? (isDark ? Colors.black26 : const Color(0xFFEEF1F6))
            : accent.withValues(alpha: active ? 0.08 : 0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active ? accent : accent.withValues(alpha: done ? 0.25 : 0.35),
          width: active ? 2 : 1.2,
        ),
        boxShadow: active
            ? [BoxShadow(color: accent.withValues(alpha: 0.25), blurRadius: 16, offset: const Offset(0, 6))]
            : const [],
      ),
      child: AspectRatio(
        aspectRatio: kIdCardAspect,
        child: busy
            ? Center(child: CircularProgressIndicator(color: accent, strokeWidth: 3))
            : done
            ? Padding(
                padding: const EdgeInsets.all(6),
                child: RotatedBox(
                  quarterTurns: turns,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.file(
                      File(imagePath!),
                      cacheWidth: 640,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Icon(Icons.broken_image_rounded, color: accent),
                    ),
                  ),
                ),
              )
            : Opacity(
                opacity: enabled ? 1 : 0.45,
                child: Stack(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Center(
                        child: IdCardArt(color: accent, back: side == CardSide.back),
                      ),
                    ),
                    PositionedDirectional(
                      start: 8,
                      end: 8,
                      bottom: 8,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: active ? accent : theme.colorScheme.surface,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: accent.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.camera_alt_rounded, size: 14, color: active ? Colors.white : accent),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  emptyLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: active ? Colors.white : accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: done ? success : (active ? accent : accent.withValues(alpha: 0.2)),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: done
                  ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                  : Text(
                      '$step',
                      style: TextStyle(
                        color: active ? Colors.white : accent,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                  if (stepLabel != null)
                    Text(
                      stepLabel!,
                      style: theme.textTheme.labelSmall?.copyWith(color: accent, fontWeight: FontWeight.w700),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Semantics(
          button: !done,
          enabled: enabled,
          label: done ? title : emptyLabel,
          image: done,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: !done && enabled && !busy ? onCapture : null,
              child: frame,
            ),
          ),
        ),
        if (actions.isNotEmpty)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final a in actions)
                IconButton(
                  tooltip: a.label,
                  onPressed: a.onTap,
                  color: accent,
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: Icon(a.icon),
                ),
            ],
          ),
      ],
    );
  }
}

/// Miniature of the printed page, drawn with the same layout math as the
/// PDF so what you see is what prints.
class IdCardSheetPreview extends StatelessWidget {
  const IdCardSheetPreview({
    super.key,
    required this.paper,
    required this.mode,
    required this.imagePaths,
    required this.turns,
    required this.sizes,
    required this.semanticLabel,
    this.labels,
  });

  final PaperMm paper;
  final CardSizeMode mode;
  final List<String> imagePaths;
  final List<int> turns;

  /// Upright size of each side (after rotation).
  final List<({int width, int height})> sizes;
  final List<String>? labels;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final width = math.min(c.maxWidth, 230.0);
        final k = width / paper.width;
        final height = paper.height * k;
        final layout = layoutCards(
          paper: paper,
          portrait: [for (final s in sizes) isPortraitImage(s.width, s.height)],
          mode: mode,
          labels: labels != null,
          labelHeightMm: kIdCardLabelMm,
        );
        const duration = Duration(milliseconds: 260);
        const curve = Curves.easeOutCubic;
        final radius = Radius.circular(kIdCardCornerMm * layout.scale * k);
        return Semantics(
          image: true,
          excludeSemantics: true,
          label: semanticLabel,
          child: AnimatedContainer(
            duration: duration,
            curve: curve,
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4),
              boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 14, offset: const Offset(0, 6)),
              ],
            ),
            child: Stack(
              children: [
                for (final (i, place) in layout.cards.indexed) ...[
                  _positioned(
                    fitImageInCard(place.card, sizes[i].width / sizes[i].height),
                    k,
                    ClipRRect(
                      borderRadius: BorderRadius.all(radius),
                      child: RotatedBox(
                        quarterTurns: turns[i],
                        child: Image.file(
                          File(imagePaths[i]),
                          fit: BoxFit.fill,
                          cacheWidth: 400,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFFE0E0E0)),
                        ),
                      ),
                    ),
                  ),
                  _positioned(
                    place.card,
                    k,
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.all(radius),
                          border: Border.all(color: const Color(0xFFBDBDBD), width: 0.6),
                        ),
                      ),
                    ),
                  ),
                  if (labels != null && place.label != null && i < labels!.length)
                    _positioned(
                      place.label!,
                      k,
                      Center(
                        child: FittedBox(
                          child: Text(
                            labels![i],
                            style: const TextStyle(color: Color(0xFF5F6368), fontWeight: FontWeight.w700, fontSize: 9),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  static Widget _positioned(MmRect r, double k, Widget child) => AnimatedPositioned(
    duration: const Duration(milliseconds: 260),
    curve: Curves.easeOutCubic,
    left: r.left * k,
    top: r.top * k,
    width: r.width * k,
    height: r.height * k,
    child: child,
  );
}

/// Small icon-over-label action for the bottom bar.
class IdCardCompactAction extends StatelessWidget {
  const IdCardCompactAction({super.key, required this.icon, required this.label, required this.accent, this.onTap});

  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = onTap == null ? theme.disabledColor : accent;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: color, size: 22),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: color, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
