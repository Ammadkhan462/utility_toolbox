import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';

/// The reader's recent documents, persisted in the app's private documents
/// folder:
///
/// * `reader_library/index.json`: metadata (see [LibraryEntry])
/// * `reader_library/<id>/<title>.pdf`: private copy of the document
/// * `reader_library/<id>/thumb.png`: first-page thumbnail
///
/// "Open with" copies live in the cache and are deleted after a day, so a
/// copy is kept here; the newest [maxCount] documents up to [maxBytes] are
/// kept and the least recently opened are evicted.
class ReaderLibrary extends StateNotifier<List<LibraryEntry>?> {
  ReaderLibrary({this.maxCount = 30, this.maxBytes = 300 * 1024 * 1024}) : super(null) {
    _loaded = _load();
  }

  /// An in-memory library for widget tests (nothing is read or written).
  @visibleForTesting
  ReaderLibrary.withEntries(List<LibraryEntry> entries)
    : maxCount = 30,
      maxBytes = 300 * 1024 * 1024,
      super(sortByRecent(entries)) {
    _loaded = Future.value();
  }

  final int maxCount;
  final int maxBytes;

  late final Future<void> _loaded;
  String? _root;
  Timer? _saveTimer;
  Future<void> _saving = Future.value();

  static const _indexName = 'index.json';
  static const _thumbName = 'thumb.png';

  /// Completes once the index has been read.
  Future<void> get ready => _loaded;

  String? get rootPath => _root;

  String? pathOf(LibraryEntry e) => _root == null ? null : p.join(_root!, e.relativePath);

  String? thumbPathOf(LibraryEntry e) =>
      _root == null || !e.hasThumb ? null : p.join(_root!, e.id, _thumbName);

  LibraryEntry? byId(String id) => state?.where((e) => e.id == id).firstOrNull;

  Future<void> _load() async {
    var entries = <LibraryEntry>[];
    try {
      final docs = await getApplicationDocumentsDirectory();
      final root = Directory(p.join(docs.path, 'reader_library'));
      await root.create(recursive: true);
      _root = root.path;
      final index = File(p.join(root.path, _indexName));
      if (await index.exists()) entries = decodeLibrary(await index.readAsString());
      // Drop rows whose file is gone, and folders nothing points to.
      final alive = <LibraryEntry>[];
      for (final e in entries) {
        if (await File(p.join(root.path, e.relativePath)).exists()) alive.add(e);
      }
      final ids = {for (final e in alive) e.id};
      await for (final item in root.list()) {
        if (item is Directory && !ids.contains(p.basename(item.path))) {
          await item.delete(recursive: true).catchError((_) => item);
        }
      }
      if (alive.length != entries.length) {
        entries = alive;
        await _writeIndex(entries);
      } else {
        entries = alive;
      }
    } catch (e) {
      debugPrint('Reader library load failed: $e');
    }
    if (mounted) state = entries;
  }

  /// Adds the PDF at [path] to the library (or finds it there already) and
  /// marks it as just opened. Returns null when it can't be kept (too big,
  /// unreadable, disk full); the caller then reads [path] directly.
  Future<LibraryEntry?> import(String path) async {
    await _loaded;
    final root = _root;
    if (root == null || !mounted) return null;
    final now = DateTime.now();

    // Reopened from the library itself.
    if (p.isWithin(root, path)) {
      final rel = p.relative(path, from: root).replaceAll('\\', '/');
      final hit = state?.where((e) => e.relativePath.replaceAll('\\', '/') == rel).firstOrNull;
      if (hit != null) return _touch(hit.copyWith(openedAt: now));
      return null;
    }

    try {
      final file = File(path);
      final size = await file.length();
      if (size <= 0 || size > maxBytes) return null;
      final fp = await _fingerprint(file, size);
      final existing = state?.where((e) => e.fingerprint == fp).firstOrNull;
      if (existing != null && await File(p.join(root, existing.relativePath)).exists()) {
        return await _touch(existing.copyWith(openedAt: now));
      }

      final id = '${now.microsecondsSinceEpoch.toRadixString(36)}${math.Random().nextInt(1 << 20).toRadixString(36)}';
      final title = titleFromPath(path);
      final folder = Directory(p.join(root, id));
      await folder.create(recursive: true);
      final fileName = safePdfFileName(title);
      try {
        await file.copy(p.join(folder.path, fileName));
      } catch (e) {
        await folder.delete(recursive: true).catchError((_) => folder);
        rethrow;
      }
      final entry = LibraryEntry(
        id: id,
        title: title,
        relativePath: '$id/$fileName',
        sizeBytes: size,
        fingerprint: fp,
        addedAt: now,
        openedAt: now,
      );
      final next = [entry, ...?state?.where((e) => e.id != existing?.id)];
      final victims = evictionVictims(next, maxCount: maxCount, maxBytes: maxBytes, keepId: id).toSet();
      if (!mounted) return entry;
      state = sortByRecent(next.where((e) => !victims.contains(e.id)));
      for (final v in {...victims, if (existing != null) existing.id}) {
        await _deleteFolder(v);
      }
      await _writeIndex(state!);
      return entry;
    } catch (e) {
      debugPrint('Reader library import failed: $e');
      return null;
    }
  }

  Future<LibraryEntry> _touch(LibraryEntry updated) async {
    _replace(updated);
    await _writeIndex(state!);
    return updated;
  }

  void _replace(LibraryEntry updated) {
    final list = state ?? const <LibraryEntry>[];
    state = sortByRecent([updated, ...list.where((e) => e.id != updated.id)]);
  }

  void _update(String id, LibraryEntry Function(LibraryEntry e) change) {
    final list = state;
    if (list == null || !mounted) return;
    final i = list.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final next = [...list];
    next[i] = change(list[i]);
    state = next;
    _scheduleSave();
  }

  /// Remembers the page being read (saved shortly after, not on every page).
  void updateProgress(String id, int page, int pageCount) =>
      _update(id, (e) => e.copyWith(lastPage: page, pageCount: pageCount));

  void setDocumentInfo(String id, {required int pageCount, required bool locked}) =>
      _update(id, (e) => e.copyWith(pageCount: pageCount, locked: locked));

  Future<void> saveThumbnail(String id, Uint8List png) async {
    final root = _root;
    if (root == null) return;
    try {
      await File(p.join(root, id, _thumbName)).writeAsBytes(png, flush: true);
      _update(id, (e) => e.copyWith(hasThumb: true));
    } catch (e) {
      debugPrint('Reader thumbnail save failed: $e');
    }
  }

  /// Takes a document off the list but keeps its file until [purge], so the
  /// removal can be undone.
  void hide(String id) {
    final list = state;
    if (list == null) return;
    state = list.where((e) => e.id != id).toList();
    _scheduleSave(immediate: true);
  }

  void restore(LibraryEntry entry) {
    if (state?.any((e) => e.id == entry.id) ?? false) return;
    _replace(entry);
    _scheduleSave(immediate: true);
  }

  /// Deletes the files of a hidden document (no-op if it was restored).
  Future<void> purge(String id) async {
    if (state?.any((e) => e.id == id) ?? false) return;
    await _deleteFolder(id);
  }

  Future<void> _deleteFolder(String id) async {
    final root = _root;
    if (root == null || id.isEmpty) return;
    final dir = Directory(p.join(root, id));
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('Reader library delete failed: $e');
    }
  }

  void _scheduleSave({bool immediate = false}) {
    _saveTimer?.cancel();
    if (immediate) {
      flush();
    } else {
      _saveTimer = Timer(const Duration(milliseconds: 800), flush);
    }
  }

  /// Writes pending changes now (e.g. when leaving the reader).
  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final list = state;
    if (list == null) return _saving;
    return _writeIndex(list);
  }

  Future<void> _writeIndex(List<LibraryEntry> entries) {
    final root = _root;
    if (root == null) return Future.value();
    final json = encodeLibrary(entries);
    // Chain writes so an older snapshot never lands after a newer one.
    _saving = _saving.then((_) async {
      try {
        final tmp = File(p.join(root, '$_indexName.tmp'));
        await tmp.writeAsString(json, flush: true);
        await tmp.rename(p.join(root, _indexName));
      } catch (e) {
        debugPrint('Reader library save failed: $e');
      }
    });
    return _saving;
  }

  static Future<String> _fingerprint(File file, int size) async {
    const chunk = 64 * 1024;
    final raf = await file.open();
    try {
      final head = await raf.read(math.min(chunk, size));
      Uint8List tail = Uint8List(0);
      if (size > chunk) {
        await raf.setPosition(math.max(chunk, size - chunk));
        tail = await raf.read(chunk);
      }
      return fileFingerprint(head, tail, size);
    } finally {
      await raf.close();
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    final list = state;
    if (list != null) _writeIndex(list);
    super.dispose();
  }
}

final readerLibraryProvider = StateNotifierProvider<ReaderLibrary, List<LibraryEntry>?>(
  (ref) => ReaderLibrary(),
);
