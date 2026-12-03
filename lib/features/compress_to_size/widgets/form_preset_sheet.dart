import 'package:flutter/material.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/form_presets.dart';
import 'package:utility_toolbox/features/compress_to_size/widgets/cts_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

String presetKindName(AppLocalizations l, PresetKind k) => switch (k) {
  PresetKind.photo => l.ctsTypePhoto,
  PresetKind.signature => l.ctsTypeSignature,
  PresetKind.thumb => l.ctsTypeThumb,
  PresetKind.photoSelfie => l.ctsTypePhotoSelfie,
};

String presetCountryName(AppLocalizations l, PresetCountry c) => switch (c) {
  PresetCountry.pakistan => l.ctsCountryPakistan,
  PresetCountry.india => l.ctsCountryIndia,
  PresetCountry.bangladesh => l.ctsCountryBangladesh,
  PresetCountry.indonesia => l.ctsCountryIndonesia,
  PresetCountry.general => l.ctsCountryGeneral,
};

/// "IBPS · Photo" (or just "Photo" for the general presets).
String presetTitle(AppLocalizations l, FormPreset p) =>
    p.exam.isEmpty ? presetKindName(l, p.kind) : '${p.exam} · ${presetKindName(l, p.kind)}';

/// "200 × 230 px · 20–50 KB" (or just the range).
String presetFacts(FormPreset p) => p.hasDimensions ? '${p.width} × ${p.height} px · ${p.rangeLabel}' : p.rangeLabel;

/// Searchable list of form presets grouped by country.
Future<FormPreset?> showFormPresetSheet(BuildContext context) => showModalBottomSheet<FormPreset>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => const _PresetSheet(),
);

class _PresetSheet extends StatefulWidget {
  const _PresetSheet();

  @override
  State<_PresetSheet> createState() => _PresetSheetState();
}

class _PresetSheetState extends State<_PresetSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final found = filterPresets(
      _query.text,
      label: (p) => presetTitle(l, p),
      countryName: (c) => presetCountryName(l, c),
    );
    final rows = <Widget>[];
    for (final country in PresetCountry.values) {
      final items = found.where((p) => p.country == country).toList();
      if (items.isEmpty) continue;
      rows.add(
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 4),
          child: Semantics(
            header: true,
            child: Text(
              '${country.flag}  ${presetCountryName(l, country)}',
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ),
      );
      for (final p in items) {
        rows.add(
          ListTile(
            contentPadding: const EdgeInsetsDirectional.fromSTEB(20, 0, 16, 0),
            minVerticalPadding: 10,
            leading: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: ctsAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(switch (p.kind) {
                PresetKind.signature => Icons.draw_rounded,
                PresetKind.thumb => Icons.fingerprint_rounded,
                _ => Icons.portrait_rounded,
              }, color: ctsAccent),
            ),
            title: Text(presetTitle(l, p), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(presetFacts(p)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).pop(p),
          ),
        );
      }
    }

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.ctsPresetsTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                TextField(
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: l.ctsPresetsSearch,
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _query.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: l.commonClear,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => setState(_query.clear),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
                CtsNote(text: l.ctsPresetsNotice, icon: Icons.campaign_outlined, color: ctsWarning),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        l.ctsPresetsEmpty,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                  )
                : ListView(controller: scroll, padding: const EdgeInsets.only(bottom: 24), children: rows),
          ),
        ],
      ),
    );
  }
}
