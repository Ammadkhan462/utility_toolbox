/// Upload specs for common exam, government and job forms. One tap sets the
/// exact pixel size (when the form fixes one) and the KB range.
///
/// Rules change every exam cycle, so the screen tells people to check the
/// latest notice. Every entry records where the numbers come from and when
/// they were last checked; only specs we could source are listed. Not
/// included for lack of a citable spec: FPSC, NADRA, NTS (Pakistan) and the
/// SSC photo (now captured live in the SSC application, no upload size).
library;

import 'dart:math' as math;

import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';

enum PresetCountry {
  pakistan('🇵🇰'),
  india('🇮🇳'),
  bangladesh('🇧🇩'),
  indonesia('🇮🇩'),
  general('📄');

  const PresetCountry(this.flag);
  final String flag;
}

enum PresetKind { photo, signature, thumb, photoSelfie }

class FormPreset {
  const FormPreset({
    required this.id,
    required this.country,
    required this.exam,
    required this.kind,
    required this.maxKb,
    this.minKb,
    this.width,
    this.height,
    required this.source,
    required this.checked,
  });

  final String id;
  final PresetCountry country;

  /// Exam / portal name (a proper noun, not translated). Empty for the
  /// general presets.
  final String exam;
  final PresetKind kind;
  final int? minKb;
  final int maxKb;

  /// Exact pixel size, or null when the form only limits the file size.
  final int? width;
  final int? height;

  /// Where the numbers come from (kept for maintenance, not shown).
  final String source;

  /// When [source] was last checked (yyyy-mm).
  final String checked;

  bool get hasDimensions => width != null && height != null;
  bool get isSignature => kind == PresetKind.signature;

  int get maxBytes => maxKb * bytesPerKb;
  int? get minBytes => minKb == null ? null : minKb! * bytesPerKb;

  /// The size the search aims at: the middle of a min–max range, or 85% of
  /// a max-only limit, so the result sits safely inside what the form
  /// accepts instead of just under the edge.
  int get searchTargetBytes {
    final min = minKb;
    final kb = min == null ? maxKb * 0.85 : (min + maxKb) / 2;
    return math.max(minTargetBytes, (kb * bytesPerKb).round());
  }

  /// "20–50 KB" or "≤ 60 KB" style range label.
  String get rangeLabel => minKb == null
      ? '≤ ${targetLabel(maxBytes)}'
      : '${targetLabel(minBytes!).replaceAll(' KB', '')}–${targetLabel(maxBytes)}';

  /// Whether [bytes] is inside the form's accepted range.
  bool accepts(int bytes) => bytes <= maxBytes && (minBytes == null || bytes >= minBytes!);
}

const formPresets = <FormPreset>[
  // ── India ──────────────────────────────────────────────────────────────
  FormPreset(
    id: 'ibps_photo',
    country: PresetCountry.india,
    exam: 'IBPS',
    kind: PresetKind.photo,
    width: 200,
    height: 230,
    minKb: 20,
    maxKb: 50,
    source:
        'IBPS PO/Clerk/RRB notices as summarised by adda247.com '
        '(ibps-rrb-photo-and-signature-size) and careerpower.in (ibps-clerk-image-resizer): '
        '200×230 px (preferred), 20–50 KB, JPG',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'ibps_signature',
    country: PresetCountry.india,
    exam: 'IBPS',
    kind: PresetKind.signature,
    width: 140,
    height: 60,
    minKb: 10,
    maxKb: 20,
    source: 'Same IBPS sources: 140×60 px (preferred), 10–20 KB, JPG',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'ibps_thumb',
    country: PresetCountry.india,
    exam: 'IBPS',
    kind: PresetKind.thumb,
    width: 240,
    height: 240,
    minKb: 20,
    maxKb: 50,
    source: 'Same IBPS sources: left thumb impression 240×240 px (3×3 cm at 200 DPI), 20–50 KB',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'ssc_signature',
    country: PresetCountry.india,
    exam: 'SSC',
    kind: PresetKind.signature,
    width: 709,
    height: 236,
    minKb: 10,
    maxKb: 20,
    source:
        'SSC CGL 2026 per pw.live (ssc-cgl-signature-upload-rules): 10–20 KB JPEG, about '
        '6.0×2.0 cm; 709×236 px = 6×2 cm at 300 DPI (SSC GD 2026 per fincalculator.in). '
        'SSC photos are captured live in the application, so no photo preset.',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'upsc_photo',
    country: PresetCountry.india,
    exam: 'UPSC',
    kind: PresetKind.photo,
    width: 500,
    height: 500,
    minKb: 20,
    maxKb: 200,
    source:
        'UPSC 2026 cycle per vajiramandravi.com and visionias.in: photo 20–200 KB JPG '
        '(older guides: 300 KB), 350×350 to 1000×1000 px; 500×500 sits inside that range',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'upsc_signature',
    country: PresetCountry.india,
    exam: 'UPSC',
    kind: PresetKind.signature,
    minKb: 20,
    maxKb: 100,
    source:
        'UPSC 2026 cycle per vajiramandravi.com and visionias.in: signature 20–100 KB JPG, '
        '350–500 px (no single fixed size, so only the KB range is set)',
    checked: '2026-12',
  ),

  // ── Pakistan ───────────────────────────────────────────────────────────
  FormPreset(
    id: 'ppsc_photo',
    country: PresetCountry.pakistan,
    exam: 'PPSC',
    kind: PresetKind.photo,
    width: 413,
    height: 531,
    maxKb: 60,
    source:
        'ppsc.gop.pk "Photograph Guidelines" PDF (Apr 2024): JPG, not more than 60 KB, '
        'at least 3.5×4.5 cm, white background; 413×531 px = 35×45 mm at 300 DPI',
    checked: '2026-12',
  ),

  // ── Bangladesh ─────────────────────────────────────────────────────────
  FormPreset(
    id: 'teletalk_photo',
    country: PresetCountry.bangladesh,
    exam: 'Teletalk',
    kind: PresetKind.photo,
    width: 300,
    height: 300,
    maxKb: 100,
    source:
        'Govt. job circulars on *.teletalk.com.bd (e.g. DG Food 2023, DPE) as summarised '
        'by tool.teamzlab.com/bd/photo-signature-resizer: photo 300×300 px, max 100 KB',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'teletalk_signature',
    country: PresetCountry.bangladesh,
    exam: 'Teletalk',
    kind: PresetKind.signature,
    width: 300,
    height: 80,
    maxKb: 60,
    source: 'Same Teletalk sources: signature 300×80 px, max 60 KB',
    checked: '2026-12',
  ),

  // ── Indonesia ──────────────────────────────────────────────────────────
  FormPreset(
    id: 'cpns_photo',
    country: PresetCountry.indonesia,
    exam: 'CPNS (SSCASN)',
    kind: PresetKind.photoSelfie,
    maxKb: 200,
    source:
        'CPNS 2024 pas foto and swafoto per idxchannel.com (citing BKN) and detik.com: '
        'JPG/JPEG, max 200 KB (pas foto on red background); no pixel size set',
    checked: '2026-12',
  ),

  // ── Any form ───────────────────────────────────────────────────────────
  FormPreset(
    id: 'generic_photo',
    country: PresetCountry.general,
    exam: '',
    kind: PresetKind.photo,
    minKb: 20,
    maxKb: 50,
    source: 'Most common photo range on Indian exam portals (see IBPS above)',
    checked: '2026-12',
  ),
  FormPreset(
    id: 'generic_signature',
    country: PresetCountry.general,
    exam: '',
    kind: PresetKind.signature,
    minKb: 10,
    maxKb: 20,
    source: 'Most common signature range on Indian exam portals (see IBPS/SSC above)',
    checked: '2026-12',
  ),
];

/// Presets whose [label] (exam + kind, already localised by the caller) or
/// country name contains every word of [query].
List<FormPreset> filterPresets(
  String query, {
  required String Function(FormPreset p) label,
  required String Function(PresetCountry c) countryName,
  List<FormPreset> presets = formPresets,
}) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return presets;
  return presets.where((p) {
    final hay = '${label(p)} ${countryName(p.country)} ${p.exam} ${p.width ?? ''}x${p.height ?? ''}'.toLowerCase();
    return words.every(hay.contains);
  }).toList();
}
