/// Pure model and rules for the PDF Reader's library of recent documents.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A PDF the user has opened, kept in the app's private library folder so
/// it can be reopened after the "Open with" cache copy is gone.
class LibraryEntry {
  const LibraryEntry({
    required this.id,
    required this.title,
    required this.relativePath,
    required this.sizeBytes,
    required this.fingerprint,
    required this.addedAt,
    required this.openedAt,
    this.pageCount = 0,
    this.lastPage = 0,
    this.locked = false,
    this.hasThumb = false,
  });

  final String id;
  final String title;

  /// Path of the PDF inside the library folder (`<id>/<name>.pdf`).
  final String relativePath;
  final int sizeBytes;

  /// Identifies the same file opened again from another place.
  final String fingerprint;
  final DateTime addedAt;
  final DateTime openedAt;

  /// 0 until the document has been opened successfully once.
  final int pageCount;

  /// 0-based page the user was last on.
  final int lastPage;

  /// Password protected: no thumbnail is stored for it.
  final bool locked;
  final bool hasThumb;

  LibraryEntry copyWith({
    String? title,
    DateTime? openedAt,
    int? pageCount,
    int? lastPage,
    bool? locked,
    bool? hasThumb,
  }) => LibraryEntry(
    id: id,
    title: title ?? this.title,
    relativePath: relativePath,
    sizeBytes: sizeBytes,
    fingerprint: fingerprint,
    addedAt: addedAt,
    openedAt: openedAt ?? this.openedAt,
    pageCount: pageCount ?? this.pageCount,
    lastPage: lastPage ?? this.lastPage,
    locked: locked ?? this.locked,
    hasThumb: hasThumb ?? this.hasThumb,
  );

  /// 0..1 share of the document read (the current page counts as read).
  double get progress => readingProgress(lastPage, pageCount);

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'path': relativePath,
    'size': sizeBytes,
    'fp': fingerprint,
    'added': addedAt.millisecondsSinceEpoch,
    'opened': openedAt.millisecondsSinceEpoch,
    'pages': pageCount,
    'page': lastPage,
    'locked': locked,
    'thumb': hasThumb,
  };

  /// Null when [json] is missing required fields.
  static LibraryEntry? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final path = json['path'];
    if (id is! String || id.isEmpty || path is! String || path.isEmpty) return null;
    int asInt(Object? v) => v is num ? v.toInt() : 0;
    DateTime asTime(Object? v) => DateTime.fromMillisecondsSinceEpoch(asInt(v));
    final pages = math.max(0, asInt(json['pages']));
    var page = math.max(0, asInt(json['page']));
    if (pages > 0 && page >= pages) page = pages - 1;
    return LibraryEntry(
      id: id,
      title: json['title'] is String ? json['title'] as String : '',
      relativePath: path,
      sizeBytes: math.max(0, asInt(json['size'])),
      fingerprint: json['fp'] is String ? json['fp'] as String : '',
      addedAt: asTime(json['added']),
      openedAt: asTime(json['opened']),
      pageCount: pages,
      lastPage: page,
      locked: json['locked'] == true,
      hasThumb: json['thumb'] == true,
    );
  }
}

/// Newest-opened first.
List<LibraryEntry> sortByRecent(Iterable<LibraryEntry> entries) =>
    entries.toList()..sort((a, b) => b.openedAt.compareTo(a.openedAt));

String encodeLibrary(List<LibraryEntry> entries) =>
    jsonEncode({'v': 1, 'docs': [for (final e in entries) e.toJson()]});

/// Reads the index file; anything unreadable yields an empty library rather
/// than an error, and broken or duplicate rows are skipped.
List<LibraryEntry> decodeLibrary(String? source) {
  if (source == null || source.trim().isEmpty) return [];
  try {
    final json = jsonDecode(source);
    final docs = json is Map ? json['docs'] : null;
    if (docs is! List) return [];
    final seen = <String>{};
    final out = <LibraryEntry>[];
    for (final row in docs) {
      final e = LibraryEntry.fromJson(row);
      if (e != null && seen.add(e.id)) out.add(e);
    }
    return sortByRecent(out);
  } catch (_) {
    return [];
  }
}

/// Ids to delete so that at most [maxCount] documents and [maxBytes] bytes
/// remain, dropping the least recently opened first. [keepId] (the document
/// being opened right now) is never evicted.
List<String> evictionVictims(
  List<LibraryEntry> entries, {
  int maxCount = 30,
  int maxBytes = 300 * 1024 * 1024,
  String? keepId,
}) {
  final sorted = sortByRecent(entries);
  final keep = keepId == null ? null : sorted.where((e) => e.id == keepId).firstOrNull;
  var count = keep == null ? 0 : 1;
  var bytes = keep?.sizeBytes ?? 0;
  final victims = <String>[];
  for (final e in sorted) {
    if (e.id == keepId) continue;
    if (count + 1 > maxCount || bytes + e.sizeBytes > maxBytes) {
      victims.add(e.id);
    } else {
      count++;
      bytes += e.sizeBytes;
    }
  }
  return victims;
}

/// `1700000000000_0_Invoice March.pdf` → `Invoice March`. Strips the
/// timestamp prefix MainActivity adds to "Open with" copies and the
/// extension. Empty when nothing readable is left.
String titleFromPath(String path) {
  var name = displayFileName(path);
  name = name.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
  name = name.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return name;
}

/// The file name the user would recognise: the last path segment without
/// the `<timestamp>_<index>_` prefix of "Open with" / share copies.
String displayFileName(String path) {
  final name = path.replaceAll('\\', '/').split('/').last;
  return name.replaceFirst(RegExp(r'^\d{10,}_\d+_'), '');
}

/// A file name that is safe on any file system and keeps the title
/// recognisable when the file is shared or handed to another tool.
String safePdfFileName(String title) {
  var base = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
  base = base.replaceAll(RegExp(r'^\.+'), '');
  if (base.length > 80) base = base.substring(0, 80).trim();
  if (base.isEmpty) base = 'document';
  return '$base.pdf';
}

/// Cheap identity for a file: its size plus a hash of its first and last
/// bytes, so the same PDF opened twice (e.g. from WhatsApp and Downloads)
/// is one library entry without hashing hundreds of megabytes.
String fileFingerprint(Uint8List head, Uint8List tail, int size) {
  final digest = md5.convert([...head, ...tail]);
  return '$size-$digest';
}

/// 0..1 share of the document read.
double readingProgress(int lastPage, int pageCount) {
  if (pageCount <= 0) return 0;
  return ((lastPage + 1) / pageCount).clamp(0.0, 1.0);
}

/// How long ago a document was opened, for "2 h ago" style labels.
enum AgoUnit { justNow, minutes, hours, yesterday, days, date }

(AgoUnit, int) timeAgo(DateTime then, DateTime now) {
  final diff = now.difference(then);
  if (diff.isNegative || diff.inMinutes < 1) return (AgoUnit.justNow, 0);
  if (diff.inMinutes < 60) return (AgoUnit.minutes, diff.inMinutes);
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(then.year, then.month, then.day);
  final days = today.difference(day).inDays;
  if (days == 0) return (AgoUnit.hours, diff.inHours.clamp(1, 23));
  if (days == 1) return (AgoUnit.yesterday, 1);
  if (days < 7) return (AgoUnit.days, days);
  return (AgoUnit.date, days);
}
