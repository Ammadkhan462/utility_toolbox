import 'package:flutter/material.dart';

/// Small pill chip used to advertise a feature/capability on a tool's
/// hero/idle screen (e.g. "On-device AI", "No internet"). Matches the
/// glass-pill badge language used in the home screen hero banner.
class FeatureBadge extends StatelessWidget {
  const FeatureBadge({
    super.key,
    required this.icon,
    required this.label,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      // Text.rich rather than a Row so a long label (or a large font scale)
      // wraps inside the pill instead of overflowing.
      child: Text.rich(
        TextSpan(
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: Icon(icon, size: 13, color: accent),
              ),
            ),
            TextSpan(text: label),
          ],
        ),
        style: TextStyle(
          color: accent,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
