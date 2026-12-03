import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_presets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

// ── Localized names ───────────────────────────────────────────────────────

String countryName(AppLocalizations l, PresetCountry c) => switch (c) {
  PresetCountry.pakistan => l.ppCountryPakistan,
  PresetCountry.india => l.ppCountryIndia,
  PresetCountry.indonesia => l.ppCountryIndonesia,
  PresetCountry.uk => l.ppCountryUk,
  PresetCountry.schengen => l.ppCountrySchengen,
  PresetCountry.usa => l.ppCountryUsa,
  PresetCountry.canada => l.ppCountryCanada,
  PresetCountry.australia => l.ppCountryAustralia,
  PresetCountry.china => l.ppCountryChina,
};

String docName(AppLocalizations l, PresetDoc d) => switch (d) {
  PresetDoc.passport => l.ppDocPassport,
  PresetDoc.visa => l.ppDocVisa,
  PresetDoc.passportVisa => l.ppDocPassportVisa,
  PresetDoc.passportForms => l.ppDocPassportForms,
  PresetDoc.visaId => l.ppDocVisaId,
  PresetDoc.forms => l.ppDocForms,
};

String bgName(AppLocalizations l, PhotoBg b) => switch (b) {
  PhotoBg.original => l.ppBgOriginal,
  PhotoBg.white => l.ppBgWhite,
  PhotoBg.lightGrey => l.ppBgLightGrey,
  PhotoBg.lightBlue => l.ppBgLightBlue,
  PhotoBg.blue => l.ppBgBlue,
  PhotoBg.red => l.ppBgRed,
};

/// Main line of a preset: the country, or "Common size" / "Custom size".
String presetTitle(AppLocalizations l, PhotoPreset p) {
  if (p.isCustom) return l.ppCustomSize;
  final c = p.country;
  return c == null ? p.sizeLabel : countryName(l, c);
}

/// Second line: document and size.
String presetSubtitle(AppLocalizations l, PhotoPreset p) {
  if (p.isCustom) return p.sizeLabel;
  final d = p.doc;
  if (p.country == null) return l.ppCommonSize;
  return d == null ? p.sizeLabel : '${docName(l, d)} · ${p.sizeLabel}';
}

// ── Step header ───────────────────────────────────────────────────────────

class PassportStepHeader extends StatelessWidget {
  const PassportStepHeader({
    super.key,
    required this.labels,
    required this.current,
    required this.enabled,
    required this.onTap,
    required this.accent,
  });

  final List<String> labels;
  final int current;
  final bool Function(int index) enabled;
  final ValueChanged<int> onTap;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = AppLocalizations.of(context);
    return Semantics(
      container: true,
      label: l.ppStepOf(current + 1, labels.length),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 4),
        child: Row(
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              if (i > 0)
                Expanded(
                  flex: 1,
                  child: Container(
                    height: 2,
                    margin: const EdgeInsetsDirectional.only(bottom: 18),
                    decoration: BoxDecoration(
                      color: i <= current ? accent : scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
                ),
              Expanded(
                flex: 3,
                child: _StepDot(
                  index: i,
                  label: labels[i],
                  state: i < current
                      ? _DotState.done
                      : i == current
                      ? _DotState.current
                      : _DotState.todo,
                  accent: accent,
                  onTap: i != current && enabled(i) ? () => onTap(i) : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

enum _DotState { done, current, todo }

class _StepDot extends StatelessWidget {
  const _StepDot({required this.index, required this.label, required this.state, required this.accent, this.onTap});

  final int index;
  final String label;
  final _DotState state;
  final Color accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = state != _DotState.todo;
    return Semantics(
      button: onTap != null,
      selected: state == _DotState.current,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? accent : Colors.transparent,
                  border: Border.all(color: active ? accent : scheme.outlineVariant, width: 1.6),
                  boxShadow: state == _DotState.current
                      ? [BoxShadow(color: accent.withValues(alpha: 0.4), blurRadius: 10)]
                      : null,
                ),
                child: state == _DotState.done
                    ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                    : Text(
                        '${index + 1}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: active ? Colors.white : scheme.onSurfaceVariant,
                        ),
                        textScaler: TextScaler.noScaling,
                      ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: state == _DotState.current ? FontWeight.w800 : FontWeight.w600,
                  color: state == _DotState.current ? accent : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Preset tile ───────────────────────────────────────────────────────────

class PresetTile extends StatelessWidget {
  const PresetTile({
    super.key,
    required this.preset,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.accent,
    required this.onTap,
    this.leadingIcon,
  });

  final PhotoPreset preset;
  final String title, subtitle;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final IconData? leadingIcon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final flag = preset.flag;
    return Semantics(
      button: true,
      selected: selected,
      label: '$title, $subtitle',
      excludeSemantics: true,
      child: Material(
        color: selected
            ? accent.withValues(alpha: isDark ? 0.18 : 0.10)
            : (isDark ? Colors.white.withValues(alpha: 0.04) : Colors.white.withValues(alpha: 0.7)),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 64),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 14, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? accent : (isDark ? Colors.white12 : accent.withValues(alpha: 0.10)),
                width: selected ? 1.6 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: isDark ? 0.16 : 0.08),
                  ),
                  child: flag.isNotEmpty
                      ? Text(flag, style: const TextStyle(fontSize: 24), textScaler: TextScaler.noScaling)
                      : Icon(leadingIcon ?? Icons.crop_portrait_rounded, color: accent, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _ShapeBadge(aspect: preset.spec.aspect, selected: selected, accent: accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tiny outline of the photo's shape with a head inside.
class _ShapeBadge extends StatelessWidget {
  const _ShapeBadge({required this.aspect, required this.selected, required this.accent});

  final double aspect;
  final bool selected;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    const h = 34.0;
    final w = (h * aspect).clamp(18.0, 40.0);
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? accent : scheme.onSurfaceVariant.withValues(alpha: 0.7);
    return SizedBox(
      width: 40,
      height: 40,
      child: Center(
        child: selected
            ? Icon(Icons.check_circle_rounded, color: accent, size: 26)
            : Container(
                width: w,
                height: h,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: color, width: 1.4),
                ),
                child: Icon(Icons.person_rounded, size: h * 0.78, color: color),
              ),
      ),
    );
  }
}

// ── Background swatch ─────────────────────────────────────────────────────

class BgSwatch extends StatelessWidget {
  const BgSwatch({
    super.key,
    required this.bg,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.accent,
    required this.onTap,
  });

  final PhotoBg bg;
  final String label;
  final bool selected, enabled;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final argb = bg.argb;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: InkWell(
          onTap: enabled
              ? () {
                  HapticFeedback.selectionClick();
                  onTap();
                }
              : null,
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: 68,
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: argb == null ? scheme.surfaceContainerHighest : Color(argb),
                      border: Border.all(color: selected ? accent : scheme.outlineVariant, width: selected ? 3.5 : 1.4),
                    ),
                    child: argb == null
                        ? Icon(Icons.landscape_rounded, color: scheme.onSurfaceVariant, size: 24)
                        : (selected
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 22,
                                  color: Color(argb).computeLuminance() > 0.5 ? Colors.black87 : Colors.white,
                                )
                              : null),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                      color: selected ? accent : null,
                    ),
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

// ── Sheet preview ─────────────────────────────────────────────────────────

/// To-scale preview of the print sheet with the rendered photo tiled.
class SheetPreview extends StatelessWidget {
  const SheetPreview({super.key, required this.layout, required this.photo, this.maxHeight = 260});

  final SheetLayout layout;
  final ImageProvider photo;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final l = layout;
    return LayoutBuilder(
      builder: (context, c) {
        var w = c.maxWidth;
        var h = w * l.sheetHeightMm / l.sheetWidthMm;
        if (h > maxHeight) {
          h = maxHeight;
          w = h * l.sheetWidthMm / l.sheetHeightMm;
        }
        final s = w / l.sheetWidthMm;
        return Center(
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(3),
              boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 14, offset: const Offset(0, 6)),
              ],
            ),
            // The sheet prints as-is, so it is laid out left-to-right even in
            // RTL languages.
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                children: [
                  for (final cell in l.cells)
                    Positioned(
                      left: cell.x * s,
                      top: cell.y * s,
                      width: l.photoWidthMm * s,
                      height: l.photoHeightMm * s,
                      child: DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(border: Border.all(color: const Color(0xFFBDBDBD), width: 0.5)),
                        child: Image(
                          image: photo,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          filterQuality: FilterQuality.medium,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ── Small pieces ──────────────────────────────────────────────────────────

class InfoChip extends StatelessWidget {
  const InfoChip({super.key, required this.icon, required this.label, required this.accent});

  final IconData icon;
  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: accent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: TextStyle(color: accent, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Honest reminder that rules change.
class OfficialRulesNote extends StatelessWidget {
  const OfficialRulesNote({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFB020).withValues(alpha: theme.brightness == Brightness.dark ? 0.12 : 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFFB020).withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, size: 20, color: Color(0xFFE09400)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(l.ppOfficialNote, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface)),
          ),
        ],
      ),
    );
  }
}

/// Bottom sheet to enter a custom size. Returns the preset or null.
Future<PhotoPreset?> showCustomSizeSheet(BuildContext context, {required Color accent, PhotoPreset? initial}) {
  return showModalBottomSheet<PhotoPreset>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _CustomSizeSheet(accent: accent, initial: initial),
  );
}

class _CustomSizeSheet extends StatefulWidget {
  const _CustomSizeSheet({required this.accent, this.initial});

  final Color accent;
  final PhotoPreset? initial;

  @override
  State<_CustomSizeSheet> createState() => _CustomSizeSheetState();
}

class _CustomSizeSheetState extends State<_CustomSizeSheet> {
  late bool _px = widget.initial?.customPx ?? false;
  late final _w = TextEditingController(text: _initialText(width: true));
  late final _h = TextEditingController(text: _initialText(width: false));

  String _initialText({required bool width}) {
    final p = widget.initial;
    if (p == null || !p.isCustom) return width ? '35' : '45';
    if (p.customPx) return '${width ? p.spec.widthPx() : p.spec.heightPx()}';
    return formatMm(width ? p.spec.widthMm : p.spec.heightMm);
  }

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  double? _value(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));

  bool get _valid {
    final w = _value(_w), h = _value(_h);
    return w != null && h != null && customSizeValid(w, h, px: _px);
  }

  void _setUnit(bool px) {
    if (px == _px) return;
    final w = _value(_w), h = _value(_h);
    setState(() {
      _px = px;
      if (w != null) _w.text = px ? '${mmToPx(w)}' : formatMm(pxToMm(w));
      if (h != null) _h.text = px ? '${mmToPx(h)}' : formatMm(pxToMm(h));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final (lo, hi) = _px ? (customMinPx, customMaxPx) : (customMinMm, customMaxMm);
    final range = l.ppCustomRange(lo.toInt().toString(), hi.toInt().toString());
    InputDecoration deco(String label) => InputDecoration(
      labelText: label,
      suffixText: _px ? 'px' : 'mm',
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.ppCustomTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(value: false, label: Text(l.ppUnitMm)),
                ButtonSegment(value: true, label: Text(l.ppUnitPx)),
              ],
              selected: {_px},
              onSelectionChanged: (s) => _setUnit(s.first),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _w,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    textInputAction: TextInputAction.next,
                    decoration: deco(l.ppWidth),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _h,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: deco(l.ppHeight),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              range,
              style: theme.textTheme.bodySmall?.copyWith(
                color: _valid ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.error,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: widget.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: _valid
                  ? () => Navigator.of(context).pop(PhotoPreset.custom(_value(_w)!, _value(_h)!, px: _px))
                  : null,
              child: Text(l.ppUseSize),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bytes → KB/MB label.
String sizeLabel(Uint8List? bytes) {
  if (bytes == null) return '';
  final kb = bytes.length / 1024;
  return kb < 1024 ? '${kb.toStringAsFixed(kb < 100 ? 1 : 0)} KB' : '${(kb / 1024).toStringAsFixed(1)} MB';
}
