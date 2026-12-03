import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:utility_toolbox/core/theme/app_colors.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Tool accent (a slightly deeper green than the home icon so text and
/// selected chips stay readable on the light theme).
const ctsAccent = Color(0xFF1FAF7A);
const ctsGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xFF2ECC8A), Color(0xFF1FAF7A)],
);
const ctsWarning = Color(0xFFE8912D);

/// Section title + optional hint, used inside cards.
class CtsSectionTitle extends StatelessWidget {
  const CtsSectionTitle({super.key, required this.title, this.hint, this.icon});

  final String title;
  final String? hint;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (icon != null) ...[Icon(icon, size: 20, color: ctsAccent), const SizedBox(width: 8)],
            Expanded(
              child: Semantics(
                header: true,
                child: Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              ),
            ),
          ],
        ),
        if (hint != null) ...[
          const SizedBox(height: 4),
          Text(hint!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ],
    );
  }
}

/// Rounded thumbnail of a prepared photo (small decode).
class CtsThumb extends StatelessWidget {
  const CtsThumb({super.key, required this.path, this.size = 64, this.radius = 14});

  final String path;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox.square(
        dimension: size,
        child: Image.file(
          File(path),
          fit: BoxFit.cover,
          cacheWidth: (size * dpr).round(),
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => ColoredBox(
            color: ctsAccent.withValues(alpha: 0.12),
            child: const Icon(Icons.image_outlined, color: ctsAccent),
          ),
        ),
      ),
    );
  }
}

class CtsPdfTile extends StatelessWidget {
  const CtsPdfTile({super.key, this.size = 64});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      gradient: const LinearGradient(colors: [Color(0xFFFF8642), Color(0xFFFF5C7A)]),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Icon(Icons.picture_as_pdf_rounded, color: Colors.white, size: size * 0.5),
  );
}

/// "What you picked" card: thumbnail(s), name and facts, plus Change.
class CtsSourceCard extends StatelessWidget {
  const CtsSourceCard({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.onChange,
  });

  final Widget leading;
  final String title;
  final String subtitle;
  final VoidCallback? onChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    // With very large text the Change button moves under the details so
    // the file name keeps enough room.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final change = TextButton(
      style: TextButton.styleFrom(minimumSize: const Size(64, 48), foregroundColor: ctsAccent),
      onPressed: onChange,
      child: Text(l.ctsChange),
    );
    return GlassCard(
      accentColor: ctsAccent,
      padding: EdgeInsetsDirectional.fromSTEB(12, 12, stacked ? 12 : 4, stacked ? 4 : 12),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                if (stacked) change,
              ],
            ),
          ),
          if (!stacked) change,
        ],
      ),
    );
  }
}

/// Up to four overlapping thumbnails for a batch of photos.
class CtsThumbStack extends StatelessWidget {
  const CtsThumbStack({super.key, required this.paths});

  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    final shown = paths.take(3).toList();
    final extra = paths.length - shown.length;
    final surface = Theme.of(context).colorScheme.surface;
    const size = 48.0, step = 18.0;
    final count = shown.length + (extra > 0 ? 1 : 0);
    return SizedBox(
      width: size + step * (count - 1),
      height: size,
      child: Stack(
        children: [
          for (var i = 0; i < shown.length; i++)
            PositionedDirectional(
              start: step * i,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: surface, width: 2),
                ),
                child: CtsThumb(path: shown[i], size: size - 4, radius: 11),
              ),
            ),
          if (extra > 0)
            PositionedDirectional(
              start: step * shown.length,
              child: Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: ctsAccent,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: surface, width: 2),
                ),
                child: Text(
                  '+$extra',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Target chips + custom value with a KB/MB switch.
class CtsTargetPicker extends StatelessWidget {
  const CtsTargetPicker({
    super.key,
    required this.chips,
    required this.selected,
    required this.custom,
    required this.onChip,
    required this.onCustom,
    required this.controller,
    required this.unit,
    required this.onUnit,
    required this.error,
    required this.info,
  });

  final List<int> chips;
  final int? selected;
  final bool custom;
  final ValueChanged<int> onChip;
  final VoidCallback onCustom;
  final TextEditingController controller;
  final SizeUnit unit;
  final ValueChanged<SizeUnit> onUnit;
  final String? error;
  final String? info;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    Widget chip(String label, bool isSelected, VoidCallback onTap) => ChoiceChip(
      label: Text(label),
      selected: isSelected,
      showCheckmark: false,
      onSelected: (_) {
        HapticFeedback.selectionClick();
        onTap();
      },
      selectedColor: ctsAccent.withValues(alpha: 0.18),
      side: BorderSide(color: isSelected ? ctsAccent : theme.colorScheme.outline, width: isSelected ? 1.6 : 1),
      labelStyle: theme.textTheme.labelLarge?.copyWith(
        fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
        color: isSelected ? ctsAccent : null,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final c in chips) chip(targetLabel(c), !custom && selected == c, () => onChip(c)),
            chip(l.ctsCustom, custom, onCustom),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: AlignmentDirectional.topStart,
          child: !custom
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsetsDirectional.only(top: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: controller,
                          autofocus: true,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                            LengthLimitingTextInputFormatter(7),
                          ],
                          decoration: InputDecoration(labelText: l.ctsCustomLabel, hintText: '75'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Padding(
                        padding: const EdgeInsetsDirectional.only(top: 4),
                        child: SegmentedButton<SizeUnit>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            minimumSize: const Size(56, 48),
                            selectedBackgroundColor: ctsAccent.withValues(alpha: 0.18),
                            selectedForegroundColor: ctsAccent,
                          ),
                          segments: const [
                            ButtonSegment(value: SizeUnit.kb, label: Text('KB')),
                            ButtonSegment(value: SizeUnit.mb, label: Text('MB')),
                          ],
                          selected: {unit},
                          onSelectionChanged: (s) => onUnit(s.first),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        if (error != null || info != null) ...[
          const SizedBox(height: 10),
          CtsNote(
            text: error ?? info!,
            icon: error != null ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            color: error != null ? theme.colorScheme.error : ctsAccent,
          ),
        ],
      ],
    );
  }
}

/// Small coloured line of help text with an icon.
class CtsNote extends StatelessWidget {
  const CtsNote({super.key, required this.text, required this.icon, this.color});

  final String text;
  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = color ?? theme.colorScheme.onSurfaceVariant;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 1),
            child: Icon(icon, size: 18, color: c),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: color == null ? c : Color.lerp(c, theme.colorScheme.onSurface, 0.25),
                height: 1.4,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Exact pixel size: presets, width × height, keep proportions, fit mode.
class CtsDimensionEditor extends StatelessWidget {
  const CtsDimensionEditor({
    super.key,
    required this.widthCtl,
    required this.heightCtl,
    required this.keepAspect,
    required this.showKeepAspect,
    required this.onKeepAspect,
    required this.fit,
    required this.onFit,
    required this.onPreset,
    required this.error,
  });

  final TextEditingController widthCtl;
  final TextEditingController heightCtl;
  final bool keepAspect;
  final bool showKeepAspect;
  final ValueChanged<bool> onKeepAspect;
  final FitMode fit;
  final ValueChanged<FitMode> onFit;
  final ValueChanged<DimPreset> onPreset;
  final String? error;

  static String presetName(AppLocalizations l, DimPreset p) => switch (p) {
    DimPreset.formPhoto => l.ctsPresetPhoto,
    DimPreset.signature => l.ctsPresetSignature,
    DimPreset.passport => l.ctsPresetPassport,
    DimPreset.square => l.ctsPresetSquare,
    DimPreset.thumb => l.ctsPresetThumb,
  };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final w = int.tryParse(widthCtl.text), h = int.tryParse(heightCtl.text);
    InputDecoration deco(String label) => InputDecoration(labelText: label);
    final digits = [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final p in DimPreset.values)
              ChoiceChip(
                showCheckmark: false,
                selected: w == p.width && h == p.height,
                selectedColor: ctsAccent.withValues(alpha: 0.18),
                side: BorderSide(color: (w == p.width && h == p.height) ? ctsAccent : theme.colorScheme.outline),
                label: Text('${presetName(l, p)}  ${p.width}×${p.height}'),
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  onPreset(p);
                },
              ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: widthCtl,
                keyboardType: TextInputType.number,
                inputFormatters: digits,
                decoration: deco(l.ctsWidth),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: ExcludeSemantics(
                child: Text(
                  '×',
                  style: theme.textTheme.titleLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            Expanded(
              child: TextField(
                controller: heightCtl,
                keyboardType: TextInputType.number,
                inputFormatters: digits,
                decoration: deco(l.ctsHeight),
              ),
            ),
          ],
        ),
        if (showKeepAspect) ...[
          const SizedBox(height: 6),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: keepAspect,
            activeTrackColor: ctsAccent,
            onChanged: onKeepAspect,
            title: Text(l.ctsKeepAspect, style: theme.textTheme.bodyLarge),
          ),
        ],
        if (!keepAspect || !showKeepAspect) ...[
          const SizedBox(height: 10),
          SegmentedButton<FitMode>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              minimumSize: const Size(0, 48),
              selectedBackgroundColor: ctsAccent.withValues(alpha: 0.18),
              selectedForegroundColor: ctsAccent,
            ),
            segments: [
              ButtonSegment(
                value: FitMode.crop,
                icon: const Icon(Icons.crop_rounded),
                label: Text(l.ctsFitCrop, maxLines: 2, textAlign: TextAlign.center),
              ),
              ButtonSegment(
                value: FitMode.pad,
                icon: const Icon(Icons.fit_screen_rounded),
                label: Text(l.ctsFitPad, maxLines: 2, textAlign: TextAlign.center),
              ),
            ],
            selected: {fit},
            onSelectionChanged: (s) => onFit(s.first),
          ),
        ],
        if (error != null) ...[
          const SizedBox(height: 10),
          CtsNote(text: error!, icon: Icons.error_outline_rounded, color: theme.colorScheme.error),
        ],
      ],
    );
  }
}

/// Green "✓ Under 50 KB" / amber "Couldn't reach" headline.
class CtsResultBadge extends StatelessWidget {
  const CtsResultBadge({super.key, required this.ok, required this.title, this.body});

  final bool ok;
  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = ok ? AppColors.success : ctsWarning;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 16, 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.45), width: 1.4),
        ),
        child: Row(
          crossAxisAlignment: body == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: Icon(ok ? Icons.check_rounded : Icons.priority_high_rounded, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: Color.lerp(color, theme.colorScheme.onSurface, 0.35),
                    ),
                  ),
                  if (body != null) ...[
                    const SizedBox(height: 3),
                    Text(body!, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Before → after sizes, percent saved and an extra facts line.
class CtsStatsCard extends StatelessWidget {
  const CtsStatsCard({
    super.key,
    required this.before,
    required this.after,
    required this.saved,
    this.details = const [],
  });

  final String before;
  final String after;
  final String? saved;
  final List<(IconData, String)> details;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    Widget size(String label, String value, {bool strong = false}) => Column(
      children: [
        Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: (strong ? theme.textTheme.headlineSmall : theme.textTheme.titleLarge)?.copyWith(
              fontWeight: FontWeight.w800,
              color: strong ? ctsAccent : null,
            ),
          ),
        ),
      ],
    );

    return GlassCard(
      accentColor: ctsAccent,
      padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 16, 14),
      child: Column(
        children: [
          Semantics(
            container: true,
            label: '${l.ctsBefore} $before, ${l.ctsAfter} $after${saved == null ? '' : ', $saved'}',
            excludeSemantics: true,
            child: Row(
              children: [
                Expanded(child: size(l.ctsBefore, before)),
                Icon(Icons.arrow_forward_rounded, color: theme.colorScheme.onSurfaceVariant),
                Expanded(child: size(l.ctsAfter, after, strong: true)),
              ],
            ),
          ),
          if (saved != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: ctsAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                saved!,
                style: theme.textTheme.labelLarge?.copyWith(color: ctsAccent, fontWeight: FontWeight.w800),
              ),
            ),
          ],
          for (final (icon, text) in details) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Zoomable before/after preview. [before] and [after] are image widgets
/// (file/memory images or rendered PDF pages).
class CtsPreview extends StatefulWidget {
  const CtsPreview({
    super.key,
    required this.before,
    required this.after,
    required this.beforeLabel,
    required this.afterLabel,
  });

  final Widget? before;
  final Widget? after;
  final String beforeLabel;
  final String afterLabel;

  @override
  State<CtsPreview> createState() => _CtsPreviewState();
}

class _CtsPreviewState extends State<CtsPreview> {
  bool _showBefore = false;
  final _zoom = TransformationController();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final child = _showBefore ? widget.before : widget.after;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<bool>(
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            minimumSize: const Size(0, 48),
            selectedBackgroundColor: ctsAccent.withValues(alpha: 0.18),
            selectedForegroundColor: ctsAccent,
          ),
          segments: [
            ButtonSegment(value: true, label: Text(l.ctsBefore)),
            ButtonSegment(value: false, label: Text(l.ctsAfter)),
          ],
          selected: {_showBefore},
          onSelectionChanged: (s) => setState(() => _showBefore = s.first),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, c) {
            final h = (c.maxWidth * 0.95).clamp(220.0, 380.0);
            return ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Container(
                height: h,
                color: isDark ? Colors.black.withValues(alpha: 0.35) : const Color(0xFFE3E5F0),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: Semantics(
                        image: true,
                        label: _showBefore ? widget.beforeLabel : widget.afterLabel,
                        child: InteractiveViewer(
                          transformationController: _zoom,
                          maxScale: 8,
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              child: KeyedSubtree(
                                key: ValueKey(_showBefore),
                                child: child ?? const CircularProgressIndicator(color: ctsAccent),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    PositionedDirectional(
                      top: 10,
                      start: 10,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _showBefore ? widget.beforeLabel : widget.afterLabel,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.pinch_rounded, size: 16, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                l.ctsZoomHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Image widget for result bytes (no downscaling, so JPEG artefacts are
/// visible when zooming in).
Widget ctsMemoryImage(Uint8List bytes) =>
    Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true, filterQuality: FilterQuality.medium);

Widget ctsFileImage(String path, {int cacheWidth = 1600}) => Image.file(
  File(path),
  fit: BoxFit.contain,
  cacheWidth: cacheWidth,
  gaplessPlayback: true,
  filterQuality: FilterQuality.medium,
);

Widget ctsRawImage(ui.Image? image) => image == null
    ? const CircularProgressIndicator(color: ctsAccent)
    : RawImage(image: image, fit: BoxFit.contain, filterQuality: FilterQuality.medium);
