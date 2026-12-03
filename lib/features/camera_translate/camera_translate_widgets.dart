import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_engine.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';
import 'package:utility_toolbox/features/translation/providers/translation_providers.dart'
    show translateLanguageDisplayName;
import 'package:utility_toolbox/features/translation/services/translation_voice_service.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Localized name for a language code, or "Detect language" for auto.
String languageLabel(AppLocalizations l, String code) =>
    code == CameraTranslatePrefs.auto ? l.cameraTranslateAutoDetect : l.translateLanguageName(code);

TextDirection directionFor(String code) =>
    isRtlLanguage(code) ? TextDirection.rtl : TextDirection.ltr;

// ─────────────────────────────────────────────────────────────────────────────
//  Language field (start screen / result header)
// ─────────────────────────────────────────────────────────────────────────────

/// "From / To" selector: caption + language name, opens a picker on tap.
class LanguageField extends StatelessWidget {
  const LanguageField({
    super.key,
    required this.caption,
    required this.value,
    required this.onTap,
    required this.accent,
    this.icon,
  });

  final String caption;
  final String value;
  final VoidCallback? onTap;
  final Color accent;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: '$caption: $value',
      excludeSemantics: true,
      child: Material(
        color: accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            if (icon != null) ...[
                              Icon(icon, size: 16, color: accent),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(
                                value,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.expand_more_rounded, color: theme.colorScheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Language picker sheet
// ─────────────────────────────────────────────────────────────────────────────

/// Searchable language list. Returns the chosen code ([CameraTranslatePrefs.auto]
/// for "Detect language"), or null when dismissed.
Future<String?> showLanguagePicker({
  required BuildContext context,
  required String title,
  required String selected,
  required List<String> codes,
  required Color accent,
  bool includeAuto = false,
  String? note,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _LanguageSheet(
      title: title,
      selected: selected,
      codes: codes,
      accent: accent,
      includeAuto: includeAuto,
      note: note,
    ),
  );
}

class _LanguageSheet extends StatefulWidget {
  const _LanguageSheet({
    required this.title,
    required this.selected,
    required this.codes,
    required this.accent,
    required this.includeAuto,
    required this.note,
  });

  final String title;
  final String selected;
  final List<String> codes;
  final Color accent;
  final bool includeAuto;
  final String? note;

  @override
  State<_LanguageSheet> createState() => _LanguageSheetState();
}

class _LanguageSheetState extends State<_LanguageSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final q = _query.trim().toLowerCase();
    final names = {for (final c in widget.codes) c: l.translateLanguageName(c)};
    final english = {
      for (final c in widget.codes)
        c: switch (CameraTranslateEngine.languageFor(c)) {
          final lang? => translateLanguageDisplayName(lang),
          null => c,
        },
    };
    final list = widget.codes
        .where((c) =>
            q.isEmpty || names[c]!.toLowerCase().contains(q) || english[c]!.toLowerCase().contains(q))
        .toList()
      ..sort((a, b) => names[a]!.compareTo(names[b]!));
    final showAuto = widget.includeAuto && q.isEmpty;

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.85,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 12),
              child: Text(
                widget.title,
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: l.cameraTranslateSearch,
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            if (widget.note != null)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 20, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.note!,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: list.isEmpty && !showAuto
                  ? Center(
                      child: Text(
                        l.cameraTranslateNoMatch,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsetsDirectional.only(bottom: 16),
                      itemCount: list.length + (showAuto ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (showAuto && i == 0) {
                          return _tile(
                            CameraTranslatePrefs.auto,
                            l.cameraTranslateAutoDetect,
                            subtitle: l.cameraTranslateAutoSubtitle,
                            icon: Icons.auto_awesome_rounded,
                          );
                        }
                        final c = list[i - (showAuto ? 1 : 0)];
                        final name = names[c]!;
                        final en = english[c]!;
                        return _tile(c, name, subtitle: en != name ? en : null);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(String code, String name, {String? subtitle, IconData? icon}) {
    final selected = code == widget.selected;
    return ListTile(
      minTileHeight: 52,
      leading: icon == null ? null : Icon(icon, color: widget.accent),
      title: Text(
        name,
        style: TextStyle(fontWeight: selected ? FontWeight.w800 : FontWeight.w500),
      ),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: selected ? Icon(Icons.check_circle_rounded, color: widget.accent) : null,
      selected: selected,
      selectedColor: widget.accent,
      onTap: () => Navigator.of(context).pop(code),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Block detail sheet
// ─────────────────────────────────────────────────────────────────────────────

Future<void> showTextDetailSheet({
  required BuildContext context,
  required String source,
  required String sourceLanguage,
  required String translation,
  required String targetLanguage,
  required bool translated,
  required Color accent,
  required Gradient gradient,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _TextDetailSheet(
      source: source,
      sourceLanguage: sourceLanguage,
      translation: translation,
      targetLanguage: targetLanguage,
      translated: translated,
      accent: accent,
      gradient: gradient,
    ),
  );
}

class _TextDetailSheet extends ConsumerStatefulWidget {
  const _TextDetailSheet({
    required this.source,
    required this.sourceLanguage,
    required this.translation,
    required this.targetLanguage,
    required this.translated,
    required this.accent,
    required this.gradient,
  });

  final String source;
  final String sourceLanguage;
  final String translation;
  final String targetLanguage;
  final bool translated;
  final Color accent;
  final Gradient gradient;

  @override
  ConsumerState<_TextDetailSheet> createState() => _TextDetailSheetState();
}

class _TextDetailSheetState extends ConsumerState<_TextDetailSheet> {
  late final TranslationVoiceService _voice = ref.read(translationVoiceServiceProvider);
  bool _speaking = false;

  @override
  void dispose() {
    if (_speaking) _voice.stopSpeaking().ignore();
    super.dispose();
  }

  Future<void> _toggleSpeak() async {
    if (_speaking) {
      await _voice.stopSpeaking();
      if (mounted) setState(() => _speaking = false);
      return;
    }
    setState(() => _speaking = true);
    try {
      final (text, code) = widget.translated
          ? (widget.translation, widget.targetLanguage)
          : (widget.source, widget.sourceLanguage);
      await _voice.speak(text, code);
    } catch (_) {
      // No voice for this language — just reset the button.
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.selectionClick();
    final l = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.commonCopied)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final main = widget.translated ? widget.translation : widget.source;

    return SingleChildScrollView(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _Section(
            label: '${l.cameraTranslateOriginal} · ${l.translateLanguageName(widget.sourceLanguage)}',
            text: widget.source,
            direction: directionFor(widget.sourceLanguage),
            style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            onCopy: widget.translated ? () => _copy(widget.source) : null,
            copyTooltip: l.commonCopy,
          ),
          const SizedBox(height: 16),
          if (widget.translated)
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 16),
              decoration: BoxDecoration(
                color: widget.accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.16 : 0.08),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: widget.accent.withValues(alpha: 0.3)),
              ),
              child: _Section(
                label: '${l.cameraTranslateTranslation} · ${l.translateLanguageName(widget.targetLanguage)}',
                text: widget.translation,
                direction: directionFor(widget.targetLanguage),
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.45),
                labelColor: widget.accent,
              ),
            )
          else
            Text(
              l.cameraTranslateAlreadyIn(l.translateLanguageName(widget.sourceLanguage)),
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: PremiumOutlineButton(
                  label: l.commonCopy,
                  icon: Icons.copy_rounded,
                  accent: widget.accent,
                  dense: true,
                  onPressed: () => _copy(main),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: PremiumButton(
                  label: _speaking ? l.commonStop : l.cameraTranslateListen,
                  icon: _speaking ? Icons.stop_rounded : Icons.volume_up_rounded,
                  gradient: widget.gradient,
                  dense: true,
                  onPressed: _toggleSpeak,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.label,
    required this.text,
    required this.direction,
    required this.style,
    this.onCopy,
    this.copyTooltip,
    this.labelColor,
  });

  final String label;
  final String text;
  final TextDirection direction;
  final TextStyle? style;
  final VoidCallback? onCopy;
  final String? copyTooltip;
  final Color? labelColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: labelColor ?? theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (onCopy != null)
              IconButton(
                onPressed: onCopy,
                tooltip: copyTooltip,
                icon: const Icon(Icons.copy_rounded, size: 20),
              ),
          ],
        ),
        const SizedBox(height: 4),
        SelectableText(text, textDirection: direction, style: style),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Result action button
// ─────────────────────────────────────────────────────────────────────────────

/// Icon-over-label action in the result toolbar (≥ 56 dp tall).
class ResultAction extends StatelessWidget {
  const ResultAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.accent,
    this.busy = false,
    this.semanticLabel,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color accent;
  final bool busy;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = onTap == null ? theme.disabledColor : accent;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: semanticLabel ?? label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox.square(
                  dimension: 26,
                  child: busy
                      ? Padding(
                          padding: const EdgeInsets.all(3),
                          child: CircularProgressIndicator(strokeWidth: 2.4, color: accent),
                        )
                      : Icon(icon, color: color, size: 24),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                  style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w700, color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
