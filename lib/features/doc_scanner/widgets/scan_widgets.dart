import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:utility_toolbox/core/widgets/feature_badge.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Building blocks shared by the Document Scanner and the ID Card Scanner.

/// Rounded surface panel used for option groups.
class ScanPanel extends StatelessWidget {
  const ScanPanel({super.key, required this.accent, required this.children, this.title, this.icon});

  final Color accent;
  final String? title;
  final IconData? icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(20);
    // A Material (not a coloured box) so list tiles and chips inside keep
    // their ink effects.
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: (isDark ? Colors.black : accent).withValues(alpha: isDark ? 0.25 : 0.06),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: theme.colorScheme.surface.withValues(alpha: isDark ? 0.72 : 0.92),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: accent.withValues(alpha: isDark ? 0.22 : 0.16)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null) ...[
                Row(
                  children: [
                    if (icon != null) ...[Icon(icon, size: 20, color: accent), const SizedBox(width: 8)],
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(title!, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

/// A labelled group of choice chips (wraps instead of overflowing, so it
/// survives large font sizes and long translations).
class ScanChoiceRow<T> extends StatelessWidget {
  const ScanChoiceRow({
    super.key,
    required this.label,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    required this.accent,
    this.iconOf,
    this.hint,
  });

  final String label;
  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final IconData Function(T value)? iconOf;
  final ValueChanged<T>? onSelected;
  final Color accent;

  /// Short explanation of the selected value, shown under the chips.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final v in values)
                ChoiceChip(
                  label: Text(labelOf(v)),
                  avatar: iconOf == null
                      ? null
                      : Icon(iconOf!(v), size: 18, color: v == selected ? Colors.white : accent),
                  showCheckmark: false,
                  selected: v == selected,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  selectedColor: accent,
                  backgroundColor: accent.withValues(alpha: 0.07),
                  side: BorderSide(color: accent.withValues(alpha: v == selected ? 0 : 0.35)),
                  labelStyle: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: v == selected ? Colors.white : theme.colorScheme.onSurface,
                  ),
                  onSelected: onSelected == null
                      ? null
                      : (_) {
                          if (v == selected) return;
                          HapticFeedback.selectionClick();
                          onSelected!(v);
                        },
                ),
            ],
          ),
          if (hint != null) ...[
            const SizedBox(height: 4),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: Text(
                hint!,
                key: ValueKey(hint),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Progress line shown above the action buttons while a job runs.
class ScanBusyLine extends StatelessWidget {
  const ScanBusyLine({super.key, required this.label, required this.accent, this.value});

  final String label;
  final Color accent;

  /// 0–1, or null for an indeterminate bar.
  final double? value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      label: label,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: value,
                minHeight: 6,
                color: accent,
                backgroundColor: accent.withValues(alpha: 0.15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ScanInlineError extends StatelessWidget {
  const ScanInlineError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsetsDirectional.all(12),
        decoration: BoxDecoration(
          color: theme.colorScheme.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.colorScheme.error.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, color: theme.colorScheme.error, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(message, style: TextStyle(color: theme.colorScheme.error)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Big friendly start card: icon bubble, headline, text, badges, action.
class ScanHeroCard extends StatelessWidget {
  const ScanHeroCard({
    super.key,
    required this.accent,
    required this.title,
    required this.body,
    this.icon,
    this.illustration,
    this.badges = const [],
    this.action,
  });

  final Color accent;
  final IconData? icon;
  final Widget? illustration;
  final String title;
  final String body;
  final List<(IconData, String)> badges;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(22, 26, 22, 22),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [accent.withValues(alpha: 0.10), theme.colorScheme.surface],
        ),
      ),
      child: Column(
        children: [
          illustration ??
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(color: accent.withValues(alpha: 0.14), shape: BoxShape.circle),
                child: Icon(icon, size: 48, color: accent),
              ),
          const SizedBox(height: 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.3),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.45),
          ),
          if (badges.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [for (final (i, t) in badges) FeatureBadge(icon: i, label: t, accent: accent)],
            ),
          ],
          if (action != null) ...[const SizedBox(height: 24), action!],
        ],
      ),
    );
  }
}

/// File name input with the extension shown as a suffix.
class ScanFileNameField extends StatelessWidget {
  const ScanFileNameField({super.key, required this.controller, required this.extension, required this.label});

  final TextEditingController controller;
  final String extension;
  final String label;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      textInputAction: TextInputAction.done,
      maxLines: 1,
      inputFormatters: [
        FilteringTextInputFormatter.deny(RegExp(r'[\\/:*?"<>|]')),
        LengthLimitingTextInputFormatter(80),
      ],
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.drive_file_rename_outline_rounded),
        suffixText: '.$extension',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}

/// "Discard this scan?" — true when the user chose to discard.
Future<bool> confirmDiscardScan(BuildContext context) async {
  final l = AppLocalizations.of(context);
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.delete_sweep_rounded),
      title: Text(l.docScanDiscardTitle),
      content: Text(l.docScanDiscardBody),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l.docScanKeepEditing)),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l.docScanDiscard),
        ),
      ],
    ),
  );
  return result ?? false;
}
