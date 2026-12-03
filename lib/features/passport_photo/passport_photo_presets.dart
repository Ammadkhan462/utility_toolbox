/// Photo sizes offered by the Passport & ID photo maker. Only sizes that are
/// widely published as official or standard are tied to a country; the rest
/// are offered as plain common sizes. The screen always reminds people to
/// check the latest official rules.
library;

import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';

enum PresetCountry {
  pakistan('🇵🇰'),
  india('🇮🇳'),
  indonesia('🇮🇩'),
  uk('🇬🇧'),
  schengen('🇪🇺'),
  usa('🇺🇸'),
  canada('🇨🇦'),
  australia('🇦🇺'),
  china('🇨🇳');

  const PresetCountry(this.flag);

  final String flag;
}

enum PresetDoc { passport, visa, passportVisa, passportForms, visaId, forms }

/// What goes behind the person.
enum PhotoBg {
  original(null),
  white(0xFFFFFFFF),
  lightGrey(0xFFE4E5E7),
  lightBlue(0xFFD5E6F6),
  blue(0xFF1D5FB5),
  red(0xFFC7202E);

  const PhotoBg(this.argb);

  /// Null = keep the photo's own background.
  final int? argb;
}

class PhotoPreset {
  const PhotoPreset({
    required this.id,
    required this.spec,
    this.country,
    this.doc,
    this.inches,
    this.keywords = '',
    this.defaultBg = PhotoBg.white,
    this.customPx = false,
  });

  /// A user-entered size. In pixel mode the size is converted at 300 DPI,
  /// so the exported photo has exactly those pixels.
  factory PhotoPreset.custom(double width, double height, {bool px = false}) {
    final w = px ? pxToMm(width) : width;
    final h = px ? pxToMm(height) : height;
    return PhotoPreset(id: customId, spec: PhotoSpec.generic(w, h), customPx: px);
  }

  static const customId = 'custom';

  final String id;
  final PhotoSpec spec;
  final PresetCountry? country;
  final PresetDoc? doc;

  /// Size label in inches (e.g. "2 × 2"), for sizes defined in inches.
  final String? inches;

  /// Extra English search words (other names, codes).
  final String keywords;
  final PhotoBg defaultBg;
  final bool customPx;

  bool get isCustom => id == customId;

  String get flag => country?.flag ?? '';

  /// "35 × 45 mm", "2 × 2 in", or "600 × 600 px" for custom pixel sizes.
  String get sizeLabel {
    if (inches != null) return '$inches in';
    if (customPx) return '${spec.widthPx()} × ${spec.heightPx()} px';
    return '${formatMm(spec.widthMm)} × ${formatMm(spec.heightMm)} mm';
  }

  /// Saved as the "last used" choice.
  String get storageKey => isCustom
      ? 'custom:${customPx ? 'px' : 'mm'}:${customPx ? spec.widthPx() : spec.widthMm}:${customPx ? spec.heightPx() : spec.heightMm}'
      : id;

  /// Inverse of [storageKey]; null when unknown or invalid.
  static PhotoPreset? fromStorageKey(String? key) {
    if (key == null || key.isEmpty) return null;
    if (key.startsWith('custom:')) {
      final parts = key.split(':');
      if (parts.length != 4) return null;
      final px = parts[1] == 'px';
      final w = double.tryParse(parts[2]), h = double.tryParse(parts[3]);
      if (w == null || h == null || !customSizeValid(w, h, px: px)) return null;
      return PhotoPreset.custom(w, h, px: px);
    }
    for (final p in photoPresets) {
      if (p.id == key) return p;
    }
    return null;
  }

  /// File-name friendly size, e.g. "35x45mm".
  String get fileTag =>
      customPx ? '${spec.widthPx()}x${spec.heightPx()}px' : '${formatMm(spec.widthMm)}x${formatMm(spec.heightMm)}mm';
}

/// Custom size limits.
const customMinMm = 10.0, customMaxMm = 150.0;
const customMinPx = 100.0, customMaxPx = 2000.0;

bool customSizeValid(double w, double h, {required bool px}) {
  final (lo, hi) = px ? (customMinPx, customMaxPx) : (customMinMm, customMaxMm);
  return w >= lo && w <= hi && h >= lo && h <= hi;
}

/// "35", "50.8" → "51" is not wanted, so one decimal only when needed.
String formatMm(double mm) {
  final r = (mm * 10).round() / 10;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(1);
}

// Head heights are chin → top of head (hair included).
const _icao3545 = PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 32, headMaxMm: 36);
const _us2x2 = PhotoSpec(widthMm: 50.8, heightMm: 50.8, headMinMm: 25.4, headMaxMm: 34.9, topGapMm: 5.5);

const photoPresets = <PhotoPreset>[
  PhotoPreset(
    id: 'pk_passport',
    country: PresetCountry.pakistan,
    doc: PresetDoc.passportForms,
    spec: _icao3545,
    keywords: 'pakistan pk nadra cnic id card form',
  ),
  PhotoPreset(
    id: 'in_passport',
    country: PresetCountry.india,
    doc: PresetDoc.passport,
    spec: _icao3545,
    keywords: 'india in bharat passport seva',
  ),
  PhotoPreset(
    id: 'in_visa',
    country: PresetCountry.india,
    doc: PresetDoc.visa,
    inches: '2 × 2',
    spec: _us2x2,
    keywords: 'india in e-visa evisa 2x2 51x51',
  ),
  PhotoPreset(
    id: 'uk_passport',
    country: PresetCountry.uk,
    doc: PresetDoc.passport,
    spec: PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 29, headMaxMm: 34),
    keywords: 'uk gb united kingdom britain england',
  ),
  PhotoPreset(
    id: 'schengen_visa',
    country: PresetCountry.schengen,
    doc: PresetDoc.visaId,
    spec: _icao3545,
    keywords: 'schengen eu europe germany france italy spain netherlands',
  ),
  PhotoPreset(
    id: 'us_passport',
    country: PresetCountry.usa,
    doc: PresetDoc.passportVisa,
    inches: '2 × 2',
    spec: _us2x2,
    keywords: 'usa us united states america green card dv lottery 2x2 51x51',
  ),
  PhotoPreset(
    id: 'ca_passport',
    country: PresetCountry.canada,
    doc: PresetDoc.passport,
    spec: PhotoSpec(widthMm: 50, heightMm: 70, headMinMm: 31, headMaxMm: 36),
    keywords: 'canada ca 50x70',
  ),
  PhotoPreset(
    id: 'au_passport',
    country: PresetCountry.australia,
    doc: PresetDoc.passport,
    spec: _icao3545,
    keywords: 'australia au',
  ),
  PhotoPreset(
    id: 'cn_visa',
    country: PresetCountry.china,
    doc: PresetDoc.visa,
    spec: PhotoSpec(widthMm: 33, heightMm: 48, headMinMm: 28, headMaxMm: 33, topGapMm: 4),
    keywords: 'china cn 33x48',
  ),
  PhotoPreset(
    id: 'id_pasfoto_3x4',
    country: PresetCountry.indonesia,
    doc: PresetDoc.forms,
    spec: PhotoSpec(widthMm: 30, heightMm: 40, headMinMm: 22, headMaxMm: 27),
    keywords: 'indonesia pas foto pasfoto 3x4 cpns skck ktp lamaran',
  ),
  PhotoPreset(
    id: 'id_pasfoto_4x6',
    country: PresetCountry.indonesia,
    doc: PresetDoc.forms,
    spec: PhotoSpec(widthMm: 40, heightMm: 60, headMinMm: 33, headMaxMm: 40),
    keywords: 'indonesia pas foto pasfoto 4x6 ijazah',
  ),
  PhotoPreset(
    id: 'id_pasfoto_2x3',
    country: PresetCountry.indonesia,
    doc: PresetDoc.forms,
    spec: PhotoSpec(widthMm: 20, heightMm: 30, headMinMm: 16, headMaxMm: 20),
    keywords: 'indonesia pas foto pasfoto 2x3',
  ),
  // Common sizes, not tied to one country.
  PhotoPreset(id: 'size_35x45', spec: _icao3545, keywords: 'passport size 35x45 3.5x4.5 biometric'),
  PhotoPreset(id: 'size_2x2', inches: '2 × 2', spec: _us2x2, keywords: '2x2 51x51 inch square'),
  PhotoPreset(
    id: 'size_40x50',
    spec: PhotoSpec(widthMm: 40, heightMm: 50, headMinMm: 31, headMaxMm: 37),
    keywords: '40x50 4x5',
  ),
  PhotoPreset(
    id: 'size_45x55',
    spec: PhotoSpec(widthMm: 45, heightMm: 55, headMinMm: 34, headMaxMm: 40),
    keywords: '45x55 4.5x5.5',
  ),
  PhotoPreset(
    id: 'size_50x60',
    spec: PhotoSpec(widthMm: 50, heightMm: 60, headMinMm: 37, headMaxMm: 44),
    keywords: '50x60 biometric turkey türkiye biyometrik',
  ),
  PhotoPreset(
    id: 'size_35x35',
    spec: PhotoSpec(widthMm: 35, heightMm: 35, headMinMm: 18, headMaxMm: 23),
    keywords: '35x35 square stamp',
  ),
];

/// Simple case-insensitive search over the localized [text] of a preset
/// (country, document, size) plus its English keywords. Every word of
/// [query] must match somewhere. "35x45", "35 × 45" and "35*45" all match.
bool presetMatches(PhotoPreset p, String text, String query) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s*[×x*]\s*'), 'x');
  final hay = norm('$text ${p.sizeLabel} ${p.keywords}');
  final words = norm(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  return words.every(hay.contains);
}
