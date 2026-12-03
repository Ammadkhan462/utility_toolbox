import 'dart:convert';

import 'package:utility_toolbox/features/sim_codes/sim_codes_data.dart';

/// `tel:` link that opens the dialer pre-filled with [code]. `#` must be
/// percent-encoded or Android treats the rest as a URI fragment and drops it.
Uri dialUri(String code) {
  final clean = code.replaceAll(RegExp(r'\s'), '');
  return Uri.parse('tel:${clean.replaceAll('#', '%23')}');
}

/// `sms:` link that opens the messages app with [body] filled in. The user
/// still has to press send.
Uri smsUri(String number, String body) {
  final to = number.replaceAll(RegExp(r'\s'), '');
  return Uri.parse(body.isEmpty ? 'sms:$to' : 'sms:$to?body=${Uri.encodeComponent(body)}');
}

/// The link a card's main button opens.
Uri launchUriFor(SimCode code) =>
    code.isSms ? smsUri(code.sms!, code.code) : dialUri(code.code);

final _codeChars = RegExp(r'^[0-9*#+]+$');

/// Normalises a user-typed short code: strips spaces and maps Arabic-Indic,
/// Persian, Devanagari and Bengali digits to ASCII.
String normalizeCode(String input) {
  final b = StringBuffer();
  for (final r in input.runes) {
    if (r == 0x20 || r == 0x2D || r == 0xA0) continue; // space, dash, nbsp
    b.writeCharCode(_asciiDigit(r) ?? r);
  }
  return b.toString();
}

int? _asciiDigit(int r) {
  const zeros = [0x0660, 0x06F0, 0x0966, 0x09E6]; // ar, fa/ur, hi, bn
  for (final z in zeros) {
    if (r >= z && r <= z + 9) return 0x30 + r - z;
  }
  return null;
}

/// A custom code can be dialed: digits, `*`, `#` and `+` only, 2–40 chars.
bool isValidCode(String input) {
  final c = normalizeCode(input);
  return c.length >= 2 && c.length <= 40 && _codeChars.hasMatch(c);
}

/// Country to preselect from the device region, or null when the region is
/// not one the tool has codes for.
String? defaultSimCountry(String? region) {
  final r = region?.toUpperCase();
  return simCountries.contains(r) ? r : null;
}

/// A code the user added themselves.
class CustomSimCode {
  const CustomSimCode(this.label, this.code);

  final String label;
  final String code;

  Map<String, String> toJson() => {'l': label, 'c': code};

  @override
  bool operator ==(Object other) =>
      other is CustomSimCode && other.label == label && other.code == code;

  @override
  int get hashCode => Object.hash(label, code);
}

String encodeCustomCodes(List<CustomSimCode> codes) =>
    jsonEncode([for (final c in codes) c.toJson()]);

/// Tolerates missing or corrupt prefs: bad entries are skipped.
List<CustomSimCode> decodeCustomCodes(String? raw) {
  if (raw == null || raw.isEmpty) return [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return [];
    return [
      for (final e in list)
        if (e is Map && e['l'] is String && e['c'] is String && isValidCode(e['c'] as String))
          CustomSimCode(e['l'] as String, e['c'] as String),
    ];
  } on FormatException {
    return [];
  }
}

/// Keeps at most two networks (dual SIM), most recent pick last; ignores
/// unknown ids.
List<String> toggleOperator(List<String> selected, String id, {int max = 2}) {
  if (selected.contains(id)) return selected.where((s) => s != id).toList();
  if (simOperatorById(id) == null) return selected;
  final next = [...selected, id];
  return next.length > max ? next.sublist(next.length - max) : next;
}

class SimCodeHit {
  const SimCodeHit(this.operator, this.code);

  final SimOperator operator;
  final SimCode code;
}

/// Searches every operator in every country. [kindLabel] gives the
/// localized card title so "balance", "saldo" or "बैलेंस" all match;
/// [countryName] lets "pakistan" match all its networks. Every word of the
/// query must match something.
List<SimCodeHit> searchSimCodes(
  String query, {
  required String Function(SimCodeKind) kindLabel,
  required String Function(String iso) countryName,
}) {
  final words = query.toLowerCase().trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return [];
  final hits = <SimCodeHit>[];
  for (final op in simOperators) {
    final opText = '${op.name} ${countryName(op.country)} ${op.country}'.toLowerCase();
    for (final c in op.codes) {
      final text = '$opText ${kindLabel(c.kind)} ${c.display} ${c.code}'.toLowerCase();
      if (words.every(text.contains)) hits.add(SimCodeHit(op, c));
    }
  }
  return hits;
}
