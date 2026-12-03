import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/ads_service.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_icon.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_images.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_ocr.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_pdf_builder.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scanner_launcher.dart';
import 'package:utility_toolbox/features/doc_scanner/widgets/scan_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

const _accent = Color(0xFFFF8642);

/// Document Scanner: Google's ML Kit scanner UI (auto edges, perspective
/// fix, filters, gallery import) for capture, then a review screen to
/// reorder, rotate, retake and delete pages, and an export to PDF — with an
/// invisible OCR text layer so the scan is searchable — or JPG images.
/// Everything runs on the phone.
class DocScannerScreen extends ConsumerStatefulWidget {
  const DocScannerScreen({super.key, @visibleForTesting this.debugPagePaths});

  /// Tests only: start on the review screen with these pages.
  final List<String>? debugPagePaths;

  @override
  ConsumerState<DocScannerScreen> createState() => _DocScannerScreenState();
}

enum _Busy { none, scanning, preparing, reading, building, saving }

class _Export {
  const _Export({required this.signature, required this.name, required this.files, required this.textMissing});

  final String signature;
  final String name;
  final List<String> files;

  /// Searchable text was wanted but the phone couldn't read any.
  final bool textMissing;
}

/// Runs in a background isolate (top-level so nothing else is captured).
Future<ScanPdfResult> _buildPdfInBackground(ScanPdfJob job) => buildScanPdf(job);

class _DocScannerScreenState extends ConsumerState<DocScannerScreen> {
  static const _prefsKey = 'doc_scan_options_v1';
  static const _maxPages = 100;

  Directory? _dir;
  List<ScanPage> _pages = const [];
  int _nextId = 0;
  String Function(AppLocalizations l)? _error;

  ScanOutput _output = ScanOutput.pdf;
  ScanPageSize _pageSize = ScanPageSize.a4;
  ScanQuality _quality = ScanQuality.standard;
  bool _searchable = true;

  final _name = TextEditingController();
  String _defaultName = '';

  _Busy _busy = _Busy.none;
  int _done = 0;
  int _total = 0;
  bool _dirty = false;

  final Map<String, Future<PreparedImage>> _prepared = {};
  final Map<String, List<ScanTextLine>> _ocr = {};
  ScanOcr? _ocrEngine;
  Future<void>? _ocrRun;
  _Export? _lastExport;

  // Drag to reorder.
  final _scroll = ScrollController();
  final _viewportKey = GlobalKey();
  int? _dragging;
  Timer? _autoScroll;
  double _autoScrollSpeed = 0;

  bool get _isBusy => _busy != _Busy.none;

  @override
  void initState() {
    super.initState();
    // Opening the tool means "scan now" — skip the empty screen.
    _loadOptions().whenComplete(() {
      if (!mounted) return;
      final debugPages = widget.debugPagePaths;
      if (debugPages != null) {
        _adoptPages(debugPages);
      } else {
        _scanNew();
      }
    });
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    _name.dispose();
    _ocrEngine?.dispose();
    final dir = _dir;
    if (dir != null) dir.delete(recursive: true).ignore();
    super.dispose();
  }

  // ── Options ─────────────────────────────────────────────────────────────

  Future<void> _loadOptions() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw == null || !mounted) return;
      final parts = raw.split('|');
      T pick<T extends Enum>(List<T> values, int i, T fallback) =>
          i < parts.length ? values.firstWhere((v) => v.name == parts[i], orElse: () => fallback) : fallback;
      setState(() {
        _output = pick(ScanOutput.values, 0, ScanOutput.pdf);
        _pageSize = pick(ScanPageSize.values, 1, ScanPageSize.a4);
        _quality = pick(ScanQuality.values, 2, ScanQuality.standard);
        _searchable = parts.length < 4 || parts[3] != '0';
      });
    } catch (_) {}
  }

  void _setOptions(VoidCallback change) {
    setState(change);
    final raw = '${_output.name}|${_pageSize.name}|${_quality.name}|${_searchable ? 1 : 0}';
    SharedPreferences.getInstance().then((prefs) => prefs.setString(_prefsKey, raw)).ignore();
    _prefetchText();
  }

  // ── Scanning ────────────────────────────────────────────────────────────

  Future<Directory> _workDir() async => _dir ??= await Directory.systemTemp.createTemp('doc_scan_');

  Future<List<String>?> _runScanner({int pageLimit = _maxPages}) async {
    if (_isBusy) return null;
    setState(() {
      _busy = _Busy.scanning;
      _error = null;
    });
    try {
      ScannerLauncher.checkSupported();
      final dir = await _workDir();
      return await ScannerLauncher.scan(into: Directory(p.join(dir.path, 'pages')), pageLimit: pageLimit);
    } on ScanLaunchException catch (e) {
      if (mounted) {
        setState(() {
          _error = switch (e.failure) {
            ScanFailure.androidOnly => (l) => l.docScanAndroidOnly,
            ScanFailure.playServices => (l) => l.docScanNeedsPlayServices(e.details),
            ScanFailure.failed => (l) => l.docScanStartFailed,
          };
        });
      }
      return null;
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _scanNew({bool freshName = false}) async {
    final paths = await _runScanner();
    if (paths == null || paths.isEmpty || !mounted) return;
    _adoptPages(paths, freshName: freshName);
  }

  /// Replaces the document with freshly scanned [paths].
  void _adoptPages(List<String> paths, {bool freshName = false}) {
    final l = AppLocalizations.of(context);
    // Keep a name the user typed before the first scan finished.
    final keepName = !freshName && _name.text.trim().isNotEmpty && _name.text != _defaultName;
    for (final page in _pages) {
      ScanImages.tryDelete(page.path);
    }
    _prepared.clear();
    _ocr.clear();
    _lastExport = null;
    setState(() {
      _pages = [for (final path in paths) ScanPage(_nextId++, path)];
      _defaultName = defaultScanName(l.docScanFilePrefix, DateTime.now());
      if (!keepName) _name.text = _defaultName;
    });
    _changed();
  }

  Future<void> _newScanFromReview() async {
    if (_dirty && !await confirmDiscardScan(context)) return;
    if (!mounted) return;
    await _scanNew(freshName: true);
  }

  Future<void> _addPages() async {
    final room = _maxPages - _pages.length;
    if (room <= 0) return;
    final paths = await _runScanner(pageLimit: room);
    if (paths == null || paths.isEmpty || !mounted) return;
    setState(() => _pages = [..._pages, for (final path in paths) ScanPage(_nextId++, path)]);
    _changed();
    // Show the new pages.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          math.min(_scroll.position.maxScrollExtent, _scroll.offset + 240),
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _retake(int id) async {
    final paths = await _runScanner(pageLimit: 1);
    if (paths == null || paths.isEmpty || !mounted) return;
    final index = _pages.indexWhere((p) => p.id == id);
    if (index < 0) return;
    setState(() => _pages = [..._pages]..[index] = ScanPage(_nextId++, paths.first));
    _changed();
  }

  // ── Editing ─────────────────────────────────────────────────────────────

  void _changed() {
    _dirty = true;
    _prefetchText();
  }

  void _rotate(int id, int by) {
    HapticFeedback.selectionClick();
    setState(() => _pages = [for (final p in _pages) p.id == id ? p.rotated(by) : p]);
    _changed();
  }

  void _move(int from, int to) {
    if (from == to || from < 0 || to < 0) return;
    setState(() => _pages = moveItem(_pages, from, to));
    _dirty = true;
  }

  void _delete(int id) {
    final l = AppLocalizations.of(context);
    final before = _pages;
    setState(() => _pages = _pages.where((p) => p.id != id).toList());
    _dirty = true;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l.docScanPageDeleted),
        action: SnackBarAction(
          label: l.commonUndo,
          onPressed: () {
            if (mounted) setState(() => _pages = before);
          },
        ),
      ),
    );
  }

  // ── Background text recognition ─────────────────────────────────────────

  void _prefetchText() {
    if (_output == ScanOutput.pdf && _searchable && _pages.isNotEmpty) _ensureText().ignore();
  }

  Future<void> _ensureText() => _ocrRun ??= _ocrLoop().whenComplete(() => _ocrRun = null);

  Future<void> _ocrLoop() async {
    final engine = _ocrEngine ??= ScanOcr(languageCode: Localizations.localeOf(context).languageCode);
    while (mounted && !engine.broken) {
      ScanPage? next;
      for (final page in _pages) {
        if (!_ocr.containsKey(page.ocrKey)) {
          next = page;
          break;
        }
      }
      if (next == null) break;
      var source = next.path;
      if (next.turns != 0) {
        try {
          // Read the page the right way up; the small copy is enough.
          source = (await _prepare(next, ScanQuality.small)).path;
        } catch (_) {
          _ocr[next.ocrKey] = const [];
          continue;
        }
      }
      final lines = await engine.recognize(source);
      if (!mounted) return;
      setState(() => _ocr[next!.ocrKey] = lines);
    }
  }

  // ── Export ──────────────────────────────────────────────────────────────

  /// Rotated / resized JPEG for [page], made once per orientation and
  /// quality (concurrent callers share the same job).
  Future<PreparedImage> _prepare(ScanPage page, ScanQuality quality) {
    final key = '${page.id}_${page.turns}_${quality.name}';
    final existing = _prepared[key];
    if (existing != null) return existing;
    final job = () async {
      final preset = qualityPreset(quality);
      final dir = await _workDir();
      return ScanImages.prepare(
        source: page.path,
        outPath: p.join(dir.path, 'prep_$key.jpg'),
        turns: page.turns,
        maxLongSide: preset.maxLongSide,
        quality: preset.jpegQuality,
        reuseOriginal: preset.maxLongSide == null,
      );
    }();
    _prepared[key] = job;
    // A failed job is forgotten so the next attempt starts fresh.
    job.then<void>((_) {}, onError: (Object _) => _prepared.remove(key)).ignore();
    return job;
  }

  String _fileName(AppLocalizations l) {
    final fallback = _defaultName.isEmpty ? defaultScanName(l.docScanFilePrefix, DateTime.now()) : _defaultName;
    return sanitizeFileName(_name.text, fallback: fallback);
  }

  Future<_Export?> _export(ScanOutput output, {bool? searchable}) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final pages = List.of(_pages);
    if (pages.isEmpty || _isBusy) return null;
    final withText = output == ScanOutput.pdf && (searchable ?? _searchable);
    final name = _fileName(l);
    final quality = _quality;
    final pageSize = _pageSize;
    final signature = exportSignature(
      output: output,
      pageSize: pageSize,
      quality: quality,
      searchable: withText,
      name: name,
      pages: pages,
    );
    final last = _lastExport;
    if (last != null && last.signature == signature && last.files.every((f) => File(f).existsSync())) return last;

    setState(() {
      _busy = _Busy.preparing;
      _done = 0;
      _total = pages.length;
    });
    try {
      final images = <PreparedImage>[];
      for (final page in pages) {
        images.add(await _prepare(page, quality));
        if (!mounted) return null;
        setState(() => _done++);
      }
      final dir = await _workDir();
      final outDir = await Directory(p.join(dir.path, 'out_${DateTime.now().microsecondsSinceEpoch}')).create();

      final _Export result;
      if (output == ScanOutput.jpg) {
        final files = <String>[];
        for (final (i, image) in images.indexed) {
          final target = p.join(outDir.path, '${pageImageName(name, i, images.length)}.jpg');
          files.add((await File(image.path).copy(target)).path);
        }
        result = _Export(signature: signature, name: name, files: files, textMissing: false);
      } else {
        var lines = [for (final _ in pages) const <ScanTextLine>[]];
        if (withText) {
          setState(() => _busy = _Busy.reading);
          // A loop that was just finishing may miss pages added meanwhile.
          for (var round = 0; round < 3; round++) {
            await _ensureText();
            if (!mounted) return null;
            if (pages.every((pg) => _ocr.containsKey(pg.ocrKey)) || (_ocrEngine?.broken ?? true)) break;
          }
          lines = [for (final page in pages) _ocr[page.ocrKey] ?? const <ScanTextLine>[]];
        }
        setState(() => _busy = _Busy.building);
        final job = ScanPdfJob(
          pages: [
            for (final (i, image) in images.indexed)
              ScanPdfPage(imagePath: image.path, width: image.width, height: image.height, lines: lines[i]),
          ],
          pageSize: pageSize,
          outPath: p.join(outDir.path, '$name.pdf'),
          title: name,
        );
        final built = await compute(_buildPdfInBackground, job);
        final textMissing = withText && built.textLines == 0 && (_ocrEngine?.broken ?? false);
        result = _Export(signature: signature, name: name, files: [built.path], textMissing: textMissing);
      }
      _lastExport = result;
      return result;
    } catch (e) {
      debugPrint('Document scanner export failed: $e');
      messenger.showSnackBar(SnackBar(content: Text(l.docScanExportFailed)));
      return null;
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ads = ref.read(adsServiceProvider);
    final output = _output;
    final export = await _export(output);
    if (export == null || !mounted) return;
    setState(() => _busy = _Busy.saving);
    String message;
    try {
      if (output == ScanOutput.pdf) {
        final outcome = await FileUtils.saveToDownloads(
          sourcePath: export.files.first,
          fileName: export.name,
          ext: 'pdf',
          toolId: 'doc_scanner',
        );
        message = outcome != SaveOutcome.downloaded
            ? l.pdfToolsSharedInstead
            : export.textMissing
            ? l.docScanNoTextLayer
            : l.docScanPdfSaved;
      } else {
        var saved = 0;
        for (final file in export.files) {
          try {
            final ok = await FileUtils.saveImageToGallery(
              bytes: await File(file).readAsBytes(),
              fileName: p.basename(file),
              toolId: 'doc_scanner',
            );
            if (ok) saved++;
          } catch (e) {
            debugPrint('Saving scanned page failed: $e');
          }
        }
        message = l.docScanPagesSaved(saved);
      }
      _dirty = false;
    } catch (e) {
      debugPrint('Saving scan failed: $e');
      message = l.commonSaveFailed;
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
    await ads.showInterstitialIfAllowed();
  }

  Future<void> _share() async {
    final output = _output;
    final export = await _export(output);
    if (export == null || !mounted) return;
    final mime = output == ScanOutput.pdf ? 'application/pdf' : 'image/jpeg';
    await Share.shareXFiles([for (final f in export.files) XFile(f, mimeType: mime)]);
  }

  Future<void> _handOff(String toolId) async {
    final tool = ToolRegistry.byId(toolId);
    if (tool == null) return;
    // Text extraction is instant when the PDF carries the OCR layer.
    final export = await _export(ScanOutput.pdf, searchable: toolId == 'pdf_to_text' ? true : null);
    if (export == null || !mounted) return;
    openTool(
      context,
      ref,
      tool,
      input: ToolInput(paths: [export.files.first], kind: InputKind.pdf),
    );
  }

  Future<void> _onPop(bool didPop, Object? _) async {
    if (didPop) return;
    if (await confirmDiscardScan(context) && mounted) {
      _dirty = false;
      Navigator.of(context).pop();
    }
  }

  // ── Drag auto-scroll ────────────────────────────────────────────────────

  void _onDragUpdate(DragUpdateDetails d) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(d.globalPosition);
    const edge = 72.0;
    double speed = 0;
    if (local.dy < edge) {
      speed = -(edge - local.dy) / edge * 14;
    } else if (local.dy > box.size.height - edge) {
      speed = (local.dy - (box.size.height - edge)) / edge * 14;
    }
    _autoScrollSpeed = speed;
    if (speed == 0) {
      _autoScroll?.cancel();
      _autoScroll = null;
    } else {
      _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
        if (!_scroll.hasClients) return;
        final pos = _scroll.position;
        final next = (pos.pixels + _autoScrollSpeed).clamp(pos.minScrollExtent, pos.maxScrollExtent);
        if (next != pos.pixels) _scroll.jumpTo(next);
      });
    }
  }

  void _endDrag() {
    _autoScroll?.cancel();
    _autoScroll = null;
    if (mounted && _dragging != null) setState(() => _dragging = null);
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final hasPages = _pages.isNotEmpty;
    return PopScope(
      canPop: !hasPages || !_dirty,
      onPopInvokedWithResult: _onPop,
      child: ToolScaffold(
        title: l.toolDocScannerTitle,
        accentColor: _accent,
        actions: [
          if (hasPages)
            IconButton(
              tooltip: l.docScanNewScan,
              onPressed: _isBusy ? null : _newScanFromReview,
              icon: const Icon(Icons.note_add_rounded),
            ),
        ],
        bottomBar: hasPages ? _bottomBar(l) : null,
        body: hasPages ? _review(l) : _intro(l),
      ),
    );
  }

  Widget _intro(AppLocalizations l) {
    final scanning = _busy == _Busy.scanning;
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 24, 20, 24),
      children: [
        ScanHeroCard(
          accent: _accent,
          icon: Icons.document_scanner_rounded,
          title: l.docScanHeadline,
          body: l.docScanIntro,
          badges: [
            (Icons.crop_free_rounded, l.docScanBadgeEdges),
            (Icons.manage_search_rounded, l.docScanBadgeSearchable),
            (Icons.lock_rounded, l.docScanBadgeOffline),
          ],
          action: PremiumButton(
            label: scanning ? l.docScanScanning : l.docScanStart,
            icon: Icons.camera_alt_rounded,
            accent: _accent,
            onPressed: scanning ? null : _scanNew,
          ),
        ),
        if (_error != null) ...[const SizedBox(height: 16), ScanInlineError(message: _error!(l))],
      ],
    );
  }

  Widget _review(AppLocalizations l) {
    final theme = Theme.of(context);
    return Listener(
      onPointerUp: (_) => _endDrag(),
      onPointerCancel: (_) => _endDrag(),
      child: AbsorbPointer(
        absorbing: _isBusy,
        child: CustomScrollView(
          key: _viewportKey,
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.docScanPageCount(_pages.length),
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.touch_app_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            l.docScanReorderHint,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                    if (_error != null) ...[const SizedBox(height: 12), ScanInlineError(message: _error!(l))],
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 12),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 132,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.7,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, i) => i == _pages.length ? _addTile(l) : _tile(l, i),
                  childCount: _pages.length + (_pages.length < _maxPages ? 1 : 0),
                  findChildIndexCallback: (key) {
                    if (key is! ValueKey<int>) return null;
                    final idx = _pages.indexWhere((p) => p.id == key.value);
                    return idx < 0 ? null : idx;
                  },
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 20, 16, 24),
              sliver: SliverList(
                delegate: SliverChildListDelegate([_optionsPanel(l), const SizedBox(height: 16), _nextStepsPanel(l)]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(AppLocalizations l, int index) {
    final page = _pages[index];
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    Widget content() => Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isDark ? Colors.white24 : Colors.black12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.10),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: RotatedBox(
                quarterTurns: page.turns,
                child: Image.file(
                  File(page.path),
                  cacheWidth: 320,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) =>
                      const Center(child: Icon(Icons.broken_image_rounded, color: Colors.black38)),
                ),
              ),
            ),
          ),
          PositionedDirectional(
            start: 6,
            bottom: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: _accent, borderRadius: BorderRadius.circular(10)),
              child: Text(
                '${index + 1}',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12),
              ),
            ),
          ),
          PositionedDirectional(
            top: 4,
            end: 4,
            child: Container(
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), shape: BoxShape.circle),
              padding: const EdgeInsets.all(3),
              child: const Icon(Icons.more_horiz_rounded, size: 16, color: Colors.white),
            ),
          ),
        ],
      ),
    );

    return KeyedSubtree(
      key: ValueKey<int>(page.id),
      child: LayoutBuilder(
        builder: (context, constraints) => DragTarget<int>(
          onWillAcceptWithDetails: (d) {
            if (d.data == page.id) return false;
            final from = _pages.indexWhere((p) => p.id == d.data);
            final to = _pages.indexWhere((p) => p.id == page.id);
            _move(from, to);
            return true;
          },
          onAcceptWithDetails: (_) => HapticFeedback.lightImpact(),
          builder: (context, _, _) => Semantics(
            button: true,
            excludeSemantics: true,
            label: l.docScanPageOf(index + 1, _pages.length),
            onTap: () => _openPage(page.id),
            customSemanticsActions: {
              if (index > 0) CustomSemanticsAction(label: l.docScanMoveEarlier): () => _move(index, index - 1),
              if (index < _pages.length - 1)
                CustomSemanticsAction(label: l.docScanMoveLater): () => _move(index, index + 1),
              CustomSemanticsAction(label: l.docScanRotateRight): () => _rotate(page.id, 1),
              CustomSemanticsAction(label: l.docScanDeletePage): () => _delete(page.id),
            },
            child: LongPressDraggable<int>(
              data: page.id,
              hapticFeedbackOnStart: true,
              onDragStarted: () => setState(() => _dragging = page.id),
              onDragUpdate: _onDragUpdate,
              onDragEnd: (_) => _endDrag(),
              onDraggableCanceled: (_, _) => _endDrag(),
              feedback: SizedBox(
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                child: Material(
                  type: MaterialType.transparency,
                  child: Transform.scale(scale: 1.06, child: content()),
                ),
              ),
              childWhenDragging: Opacity(opacity: 0.25, child: content()),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _openPage(page.id),
                  child: Opacity(opacity: _dragging == page.id ? 0.25 : 1, child: content()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _addTile(AppLocalizations l) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      label: l.docScanAddPages,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _addPages,
          child: Ink(
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _accent.withValues(alpha: 0.5), width: 1.4),
            ),
            child: ExcludeSemantics(
              child: LayoutBuilder(
                // Scales down rather than overflowing with very large text.
                builder: (context, c) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: c.maxWidth,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(color: _accent.withValues(alpha: 0.15), shape: BoxShape.circle),
                            child: const Icon(Icons.add_a_photo_rounded, color: _accent),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l.docScanAddPages,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(color: _accent, fontWeight: FontWeight.w800),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openPage(int id) async {
    final l = AppLocalizations.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final index = _pages.indexWhere((p) => p.id == id);
          if (index < 0) return const SizedBox.shrink();
          final page = _pages[index];
          final theme = Theme.of(ctx);
          final maxPreview = MediaQuery.sizeOf(ctx).height * 0.42;
          void rotate(int by) {
            _rotate(id, by);
            setSheet(() {});
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l.docScanPageOf(index + 1, _pages.length),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxPreview),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: RotatedBox(
                        key: ValueKey(page.ocrKey),
                        quarterTurns: page.turns,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.file(
                            File(page.path),
                            cacheWidth: 900,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            semanticLabel: l.docScanPageOf(index + 1, _pages.length),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: PremiumOutlineButton(
                          label: l.docScanRotateLeft,
                          icon: Icons.rotate_left_rounded,
                          accent: _accent,
                          dense: true,
                          onPressed: () => rotate(-1),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: PremiumOutlineButton(
                          label: l.docScanRotateRight,
                          icon: Icons.rotate_right_rounded,
                          accent: _accent,
                          dense: true,
                          onPressed: () => rotate(1),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    leading: const Icon(Icons.camera_alt_rounded, color: _accent),
                    title: Text(l.docScanRetake),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _retake(id);
                    },
                  ),
                  ListTile(
                    leading: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                    title: Text(l.docScanDeletePage, style: TextStyle(color: theme.colorScheme.error)),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _delete(id);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _optionsPanel(AppLocalizations l) {
    final isPdf = _output == ScanOutput.pdf;
    return ScanPanel(
      accent: _accent,
      title: l.docScanOutputTitle,
      icon: Icons.tune_rounded,
      children: [
        ScanChoiceRow<ScanOutput>(
          label: l.docScanFormatLabel,
          values: ScanOutput.values,
          selected: _output,
          accent: _accent,
          labelOf: (o) => o == ScanOutput.pdf ? l.docScanFormatPdf : l.docScanFormatJpg,
          iconOf: (o) => o == ScanOutput.pdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
          onSelected: (o) => _setOptions(() => _output = o),
        ),
        if (isPdf)
          ScanChoiceRow<ScanPageSize>(
            label: l.docScanPageSizeLabel,
            values: ScanPageSize.values,
            selected: _pageSize,
            accent: _accent,
            labelOf: (s) => switch (s) {
              ScanPageSize.a4 => l.docScanSizeA4,
              ScanPageSize.letter => l.docScanSizeLetter,
              ScanPageSize.fit => l.docScanSizeFit,
            },
            onSelected: (s) => _setOptions(() => _pageSize = s),
          ),
        ScanChoiceRow<ScanQuality>(
          label: l.docScanQualityLabel,
          values: ScanQuality.values,
          selected: _quality,
          accent: _accent,
          labelOf: (q) => switch (q) {
            ScanQuality.small => l.docScanQualitySmall,
            ScanQuality.standard => l.docScanQualityStandard,
            ScanQuality.high => l.docScanQualityHigh,
          },
          hint: switch (_quality) {
            ScanQuality.small => l.docScanQualitySmallHint,
            ScanQuality.standard => l.docScanQualityStandardHint,
            ScanQuality.high => l.docScanQualityHighHint,
          },
          onSelected: (q) => _setOptions(() => _quality = q),
        ),
        if (isPdf)
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            activeTrackColor: _accent,
            secondary: const Icon(Icons.manage_search_rounded, color: _accent),
            title: Text(l.docScanSearchable, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(l.docScanSearchableHint),
            value: _searchable,
            onChanged: (v) => _setOptions(() => _searchable = v),
          ),
        const SizedBox(height: 8),
        ScanFileNameField(controller: _name, extension: isPdf ? 'pdf' : 'jpg', label: l.docScanFileName),
      ],
    );
  }

  Widget _nextStepsPanel(AppLocalizations l) {
    return ScanPanel(
      accent: _accent,
      title: l.docScanNextSteps,
      icon: Icons.auto_awesome_rounded,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _HandOffTile(
                toolId: 'pdf_to_text',
                label: l.docScanActionExtract,
                onTap: () => _handOff('pdf_to_text'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _HandOffTile(toolId: 'sign_pdf', label: l.docScanActionSign, onTap: () => _handOff('sign_pdf')),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _HandOffTile(
                toolId: 'compress_to_size',
                label: l.docScanActionCompress,
                onTap: () => _handOff('compress_to_size'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  String? _busyLabel(AppLocalizations l) => switch (_busy) {
    _Busy.none => null,
    _Busy.scanning => l.docScanScanning,
    _Busy.preparing => l.docScanBusyPreparing(_done, _total),
    _Busy.reading => l.docScanBusyReading(_textDone(), _pages.length),
    _Busy.building => l.docScanBusyBuilding,
    _Busy.saving => l.docScanBusySaving,
  };

  int _textDone() => _pages.where((p) => _ocr.containsKey(p.ocrKey)).length;

  double? _busyValue() => switch (_busy) {
    _Busy.preparing => _total == 0 ? null : _done / _total,
    _Busy.reading => _pages.isEmpty ? null : _textDone() / _pages.length,
    _ => null,
  };

  Widget _bottomBar(AppLocalizations l) {
    final theme = Theme.of(context);
    final label = _busyLabel(l);
    final isPdf = _output == ScanOutput.pdf;
    return Material(
      color: theme.colorScheme.surface.withValues(alpha: 0.97),
      elevation: 8,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              child: label == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 10),
                      child: ScanBusyLine(label: label, accent: _accent, value: _busyValue()),
                    ),
            ),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: PremiumButton(
                    label: isPdf ? l.docScanSavePdf : l.docScanSaveImages,
                    icon: Icons.download_rounded,
                    accent: _accent,
                    dense: true,
                    onPressed: _isBusy ? null : _save,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: PremiumOutlineButton(
                    label: l.commonShare,
                    icon: Icons.share_rounded,
                    accent: _accent,
                    dense: true,
                    onPressed: _isBusy ? null : _share,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One "do more" shortcut: the target tool's own icon and a short verb.
class _HandOffTile extends StatelessWidget {
  const _HandOffTile({required this.toolId, required this.label, required this.onTap});

  final String toolId;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tool = ToolRegistry.byId(toolId);
    final theme = Theme.of(context);
    if (tool == null) return const SizedBox.shrink();
    return Semantics(
      button: true,
      label: label,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Ink(
            decoration: BoxDecoration(
              color: tool.colors.first.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: tool.colors.first.withValues(alpha: 0.25)),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 96),
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ToolIcon(icon: tool.icon, colors: tool.colors, size: 42),
                      const SizedBox(height: 8),
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
