import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/platform/keep_awake.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/gradient_icon_badge.dart';
import 'package:utility_toolbox/core/widgets/loading_indicator.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_icon.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';
import 'package:utility_toolbox/features/pdf_reader/services/page_render_cache.dart';
import 'package:utility_toolbox/features/pdf_reader/services/pdf_text_worker.dart';
import 'package:utility_toolbox/features/pdf_reader/services/read_aloud.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_document.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_library.dart';
import 'package:utility_toolbox/features/pdf_reader/widgets/reader_common.dart';
import 'package:utility_toolbox/features/pdf_reader/widgets/reader_document_view.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Tools the reader can hand the open PDF to, in menu order.
const _pdfToolIds = [
  'sign_pdf',
  'compress_pdf',
  'compress_to_size',
  'pdf_to_images',
  'pdf_to_text',
  'organize_pdf',
  'watermark_pdf',
  'merge_pdf',
  'protect_pdf',
];

const _themePrefKey = 'pdf_reader_theme_v1';

enum _Phase { loading, password, ready, error }

/// Reading one document: opens it (asking for a password if needed), keeps
/// it in the library, restores the last page and offers search, page
/// colours, read aloud, share, print and the other PDF tools.
class ReaderSession extends ConsumerStatefulWidget {
  const ReaderSession({super.key, required this.path});

  final String path;

  @override
  ConsumerState<ReaderSession> createState() => _ReaderSessionState();
}

class _ReaderSessionState extends ConsumerState<ReaderSession> {
  final _loader = const ReaderDocumentLoader();
  final _view = ReaderViewController();
  late final ReaderLibrary _library = ref.read(readerLibraryProvider.notifier);

  _Phase _phase = _Phase.loading;
  ReaderOpenProblem? _problem;
  LibraryEntry? _entry;
  late String _filePath = widget.path;
  Uint8List? _raw;
  ReaderDocument? _doc;
  ReaderTheme _theme = ReaderTheme.day;

  // Password
  final _password = TextEditingController();
  bool _obscure = true;
  bool _wrongPassword = false;
  bool _unlocking = false;

  // Text work (search, read aloud) — started on first use.
  Future<PdfTextWorker?>? _worker;

  // Search
  bool _searchOpen = false;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  Timer? _debounce;
  StreamSubscription<SearchEvent>? _searchSub;
  String _lastQuery = '';
  List<SearchHit> _hits = const [];
  Map<int, List<Rect>> _hitsByPage = const {};
  int _active = -1;
  int _searchFrom = 0;
  bool _searching = false;
  bool _noText = false;
  double _searchProgress = 0;

  // Read aloud
  final _tts = ReadAloud();
  bool _speaking = false;
  int _speakingPage = -1;
  int _speakSession = 0;

  @override
  void initState() {
    super.initState();
    _view.page.addListener(_onPageChanged);
    _loadTheme();
    _open();
    // Reading can take a while without touching the screen.
    KeepAwake.set(true);
  }

  @override
  void dispose() {
    _view.page.removeListener(_onPageChanged);
    KeepAwake.set(false);
    _library.flush();
    _debounce?.cancel();
    _searchSub?.cancel();
    _worker?.then((w) => w?.dispose());
    _speakSession++;
    _tts.dispose();
    _password.dispose();
    _query.dispose();
    _queryFocus.dispose();
    _view.dispose();
    super.dispose();
  }

  // ── Opening ───────────────────────────────────────────────────────────

  Future<void> _loadTheme() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final i = prefs.getInt(_themePrefKey) ?? 0;
      if (mounted && i >= 0 && i < ReaderTheme.values.length) {
        setState(() => _theme = ReaderTheme.values[i]);
      }
    } catch (_) {}
  }

  Future<void> _setTheme(ReaderTheme theme) async {
    setState(() => _theme = theme);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_themePrefKey, theme.index);
    } catch (_) {}
  }

  Future<void> _open() async {
    setState(() {
      _phase = _Phase.loading;
      _problem = null;
    });
    final entry = await _library.import(widget.path);
    if (!mounted) return;
    _entry = entry;
    _filePath = (entry == null ? null : _library.pathOf(entry)) ?? widget.path;
    try {
      final bytes = await _loader.readBytes(_filePath);
      _raw = bytes;
      final doc = await _loader.open(bytes);
      if (mounted) _ready(doc);
    } on ReaderOpenException catch (e) {
      if (!mounted) return;
      if (e.problem == ReaderOpenProblem.needsPassword) {
        if (entry != null) _library.setDocumentInfo(entry.id, pageCount: entry.pageCount, locked: true);
        setState(() => _phase = _Phase.password);
      } else {
        _fail(e.problem);
      }
    }
  }

  void _fail(ReaderOpenProblem problem) {
    // A file we can't read shouldn't sit in the library.
    final entry = _entry;
    if (entry != null && entry.pageCount == 0) {
      _library.hide(entry.id);
      _library.purge(entry.id);
      _entry = null;
    }
    setState(() {
      _phase = _Phase.error;
      _problem = problem;
    });
  }

  Future<void> _unlock() async {
    final raw = _raw;
    final password = _password.text;
    if (raw == null || password.isEmpty || _unlocking) return;
    setState(() {
      _unlocking = true;
      _wrongPassword = false;
    });
    try {
      final doc = await _loader.unlock(raw, password);
      if (!mounted) return;
      _password.clear();
      _raw = null; // only the decrypted copy is needed from now on
      _ready(doc);
    } on ReaderOpenException catch (e) {
      if (!mounted) return;
      if (e.problem == ReaderOpenProblem.wrongPassword || e.problem == ReaderOpenProblem.needsPassword) {
        setState(() => _wrongPassword = true);
      } else {
        _fail(e.problem);
      }
    } finally {
      if (mounted) setState(() => _unlocking = false);
    }
  }

  void _ready(ReaderDocument doc) {
    final entry = _entry;
    setState(() {
      _doc = doc;
      _phase = _Phase.ready;
    });
    if (entry != null) {
      _library.setDocumentInfo(entry.id, pageCount: doc.pageCount, locked: doc.encrypted);
      // Thumbnails are only kept for unprotected files.
      if (!doc.encrypted && !entry.hasThumb) {
        renderThumbnailPng(doc.bytes, doc.pages.first).then((png) {
          if (png != null) _library.saveThumbnail(entry.id, png);
        });
      }
    }
  }

  int get _initialPage {
    final entry = _entry;
    final doc = _doc;
    if (entry == null || doc == null) return 0;
    return entry.lastPage.clamp(0, doc.pageCount - 1);
  }

  void _onPageChanged() {
    final entry = _entry;
    final doc = _doc;
    if (entry == null || doc == null) return;
    _library.updateProgress(entry.id, _view.page.value, doc.pageCount);
  }

  Future<PdfTextWorker?> _ensureWorker() {
    final doc = _doc;
    if (doc == null) return Future.value(null);
    return _worker ??= PdfTextWorker.spawn(doc.bytes).then<PdfTextWorker?>((w) {
      if (!mounted) {
        w.dispose();
        return null;
      }
      return w;
    }).catchError((Object e) {
      debugPrint('Text worker failed: $e');
      return null;
    });
  }

  // ── Search ────────────────────────────────────────────────────────────

  void _openSearch() {
    _stopSpeaking();
    setState(() => _searchOpen = true);
    _ensureWorker();
    WidgetsBinding.instance.addPostFrameCallback((_) => _queryFocus.requestFocus());
  }

  void _closeSearch() {
    _debounce?.cancel();
    _searchSub?.cancel();
    _searchSub = null;
    _worker?.then((w) => w?.cancelSearch());
    _queryFocus.unfocus();
    setState(() {
      _searchOpen = false;
      _lastQuery = '';
      _hits = const [];
      _hitsByPage = const {};
      _active = -1;
      _searching = false;
      _noText = false;
    });
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => _search(value));
  }

  Future<void> _search(String raw) async {
    final query = raw.trim();
    if (query == _lastQuery) return;
    _lastQuery = query;
    await _searchSub?.cancel();
    _searchSub = null;
    if (!mounted) return;
    setState(() {
      _hits = const [];
      _hitsByPage = const {};
      _active = -1;
      _noText = false;
      _searchProgress = 0;
      _searching = query.length >= 2;
      _searchFrom = _view.page.value;
    });
    if (query.length < 2) return;
    final worker = await _ensureWorker();
    if (!mounted || worker == null || query != _lastQuery) {
      if (mounted && worker == null) setState(() => _searching = false);
      return;
    }
    _searchSub = worker.search(query).listen(_onSearchEvent);
  }

  void _onSearchEvent(SearchEvent event) {
    final doc = _doc;
    if (!mounted || doc == null) return;
    switch (event) {
      case SearchPageHits(:final page, :final rects, :final scanned, :final total):
        final size = doc.pages[page].visualSize;
        final pageHits = sortHits([
          for (final r in rects)
            if (normalizeHitRect(r, size) case final n?) SearchHit(page, n),
        ]);
        setState(() {
          _searchProgress = total == 0 ? 1 : scanned / total;
          if (pageHits.isNotEmpty) {
            _hits = [..._hits, ...pageHits];
            _hitsByPage = {..._hitsByPage, page: [for (final h in pageHits) h.rect]};
          }
        });
        if (_active < 0 && pageHits.isNotEmpty && page >= _searchFrom) _select(_hits.length - pageHits.length);
      case SearchDone(:final hasAnyText):
        setState(() {
          _searching = false;
          _searchProgress = 1;
          _noText = !hasAnyText;
        });
        if (_active < 0 && _hits.isNotEmpty) _select(firstHitFrom(_hits, _searchFrom));
    }
  }

  void _select(int index) {
    if (_hits.isEmpty) return;
    final i = index % _hits.length;
    setState(() => _active = i < 0 ? i + _hits.length : i);
    _view.showHit(_hits[_active]);
  }

  // ── Read aloud ────────────────────────────────────────────────────────

  Future<void> _toggleSpeaking() async {
    if (_speaking) {
      _stopSpeaking();
      return;
    }
    final doc = _doc;
    if (doc == null) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final appLanguage = Localizations.localeOf(context).languageCode;
    final session = ++_speakSession;
    setState(() {
      _speaking = true;
      _speakingPage = _view.page.value;
    });
    final worker = await _ensureWorker();
    if (worker == null) {
      if (mounted) setState(() => _speaking = false);
      messenger.showSnackBar(SnackBar(content: Text(l.readerNoTextToRead)));
      return;
    }
    var page = _view.page.value;
    var emptyRun = 0;
    var spokeAnything = false;
    while (mounted && session == _speakSession && page < doc.pageCount) {
      final text = textForSpeech(await worker.pageText(page));
      if (!mounted || session != _speakSession) return;
      if (text.isEmpty) {
        // Skip blank pages, but give up on scanned documents.
        if (++emptyRun >= 3) break;
        page++;
        continue;
      }
      emptyRun = 0;
      spokeAnything = true;
      setState(() => _speakingPage = page);
      if (_view.page.value != page) _view.jumpToPage(page, animate: true);
      final ok = await _tts.speak(text, guessSpeechLanguage(text, appLanguage));
      if (!ok) break;
      page++;
    }
    if (!mounted || session != _speakSession) return;
    setState(() {
      _speaking = false;
      _speakingPage = -1;
    });
    if (!spokeAnything) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.readerNoTextToRead)));
    }
  }

  void _stopSpeaking() {
    if (!_speaking) return;
    _speakSession++;
    _tts.stop();
    setState(() {
      _speaking = false;
      _speakingPage = -1;
    });
  }

  // ── Actions ───────────────────────────────────────────────────────────

  String _title(AppLocalizations l) {
    final t = _entry?.title ?? titleFromPath(widget.path);
    return t.isEmpty ? l.toolPdfReaderTitle : t;
  }

  Future<void> _share() async {
    try {
      await Share.shareXFiles([XFile(_filePath, mimeType: 'application/pdf')]);
    } catch (e) {
      debugPrint('Share failed: $e');
    }
  }

  Future<void> _print() async {
    final doc = _doc;
    if (doc == null) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = _title(l);
    try {
      await Printing.layoutPdf(onLayout: (_) async => doc.bytes, name: name);
    } catch (e) {
      debugPrint('Print failed: $e');
      messenger.showSnackBar(SnackBar(content: Text(l.readerPrintFailed)));
    }
  }

  void _showTools() {
    _stopSpeaking();
    final tools = [for (final id in _pdfToolIds) ?ToolRegistry.byId(id)];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _ToolsSheet(
        tools: tools,
        onPick: (tool) {
          Navigator.of(sheetContext).pop();
          openTool(context, ref, tool, input: ToolInput(paths: [_filePath], kind: InputKind.pdf));
        },
      ),
    );
  }

  Future<void> _goToPage() async {
    final doc = _doc;
    if (doc == null) return;
    final page = await showDialog<int>(
      context: context,
      builder: (_) => _GoToPageDialog(current: _view.page.value, total: doc.pageCount),
    );
    if (page != null && mounted) _view.jumpToPage(page);
  }

  // ── Build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final ready = _phase == _Phase.ready && _doc != null;
    return PopScope(
      canPop: !_searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) _closeSearch();
      },
      child: ToolScaffold(
        title: _title(l),
        accentColor: readerAccent,
        actions: ready
            ? [
                IconButton(
                  tooltip: l.commonSearch,
                  icon: const Icon(Icons.search_rounded),
                  onPressed: _searchOpen ? _closeSearch : _openSearch,
                ),
                _ThemeMenu(theme: _theme, onSelected: _setTheme),
                PopupMenuButton<int>(
                  tooltip: MaterialLocalizations.of(context).showMenuTooltip,
                  onSelected: (v) => v == 0 ? _goToPage() : _print(),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 0,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.format_list_numbered_rounded),
                        title: Text(l.readerGoToPage),
                      ),
                    ),
                    PopupMenuItem(
                      value: 1,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.print_rounded),
                        title: Text(l.readerPrint),
                      ),
                    ),
                  ],
                ),
              ]
            : null,
        bottomBar: ready ? _bottomBar(l) : null,
        body: switch (_phase) {
          _Phase.loading => LoadingIndicator(message: l.readerLoading),
          _Phase.password => _passwordView(l),
          _Phase.error => _errorView(l),
          _Phase.ready => _readerView(l),
        },
      ),
    );
  }

  Widget _readerView(AppLocalizations l) {
    final doc = _doc!;
    return Stack(
      children: [
        Positioned.fill(
          child: ReaderDocumentView(
            document: doc,
            controller: _view,
            theme: _theme,
            initialPage: _initialPage,
            pageLabel: (p) => l.readerPageOf(p + 1, doc.pageCount),
            hits: _hitsByPage,
            activeHit: _active >= 0 && _active < _hits.length ? _hits[_active] : null,
          ),
        ),
        if (doc.pageCount > 4)
          Positioned.fill(
            child: _FastScroller(controller: _view, total: doc.pageCount),
          ),
        PositionedDirectional(
          start: 0,
          end: 0,
          bottom: 12,
          child: Center(
            child: _PagePill(
              controller: _view,
              total: doc.pageCount,
              onTap: _goToPage,
              speakingPage: _speakingPage,
            ),
          ),
        ),
        if (_searchOpen)
          PositionedDirectional(
            start: 8,
            end: 8,
            top: 8,
            child: _searchBar(l),
          ),
      ],
    );
  }

  Widget _searchBar(AppLocalizations l) {
    final theme = Theme.of(context);
    final String status;
    if (_hits.isNotEmpty) {
      status = l.readerSearchCount(_active < 0 ? 0 : _active + 1, _hits.length);
    } else if (_searching) {
      status = l.readerSearching;
    } else if (_lastQuery.length >= 2) {
      status = _noText ? l.readerSearchNoText : l.readerSearchNoMatches;
    } else {
      status = '';
    }
    return GlassCard(
      accentColor: readerAccent,
      padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 4, 4),
      borderRadius: 18,
      fillOpacity: 0.95,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.search_rounded, color: readerAccent),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _query,
                  focusNode: _queryFocus,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: l.readerSearchHint,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                  ),
                  onChanged: _onQueryChanged,
                  onSubmitted: (v) {
                    _debounce?.cancel();
                    if (v.trim() == _lastQuery && _hits.isNotEmpty) {
                      _select(_active + 1);
                      _queryFocus.requestFocus();
                    } else {
                      _search(v);
                    }
                  },
                ),
              ),
              IconButton(
                tooltip: l.readerSearchPrevious,
                onPressed: _hits.isEmpty ? null : () => _select(_active - 1),
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
              ),
              IconButton(
                tooltip: l.readerSearchNext,
                onPressed: _hits.isEmpty ? null : () => _select(_active + 1),
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
              IconButton(
                tooltip: l.readerSearchClose,
                onPressed: _closeSearch,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          if (status.isNotEmpty || _searching)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(0, 0, 10, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        status,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (_searching)
                    SizedBox(
                      width: 56,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: _searchProgress == 0 ? null : _searchProgress,
                          minHeight: 3,
                          color: readerAccent,
                          backgroundColor: readerAccent.withValues(alpha: 0.15),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _bottomBar(AppLocalizations l) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: isDark ? 0.92 : 0.96),
        border: Border(top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          _BarButton(icon: Icons.handyman_rounded, label: l.readerTools, onTap: _showTools),
          _BarButton(
            icon: _speaking ? Icons.stop_circle_rounded : Icons.headphones_rounded,
            label: _speaking ? l.commonStop : l.readerListen,
            active: _speaking,
            onTap: _toggleSpeaking,
          ),
          _BarButton(icon: Icons.share_rounded, label: l.commonShare, onTap: _share),
          _BarButton(icon: Icons.print_rounded, label: l.readerPrint, onTap: _print),
        ],
      ),
    );
  }

  Widget _passwordView(AppLocalizations l) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: GlassCard(
            accentColor: readerAccent,
            padding: const EdgeInsets.all(22),
            child: AutofillGroup(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(
                    child: GradientIconBadge(icon: Icons.lock_rounded, gradient: readerGradient, size: 52, iconSize: 26),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l.readerPasswordTitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l.readerPasswordBody,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _password,
                    obscureText: _obscure,
                    autofocus: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _unlock(),
                    onChanged: (_) {
                      if (_wrongPassword) setState(() => _wrongPassword = false);
                    },
                    decoration: InputDecoration(
                      labelText: l.readerPasswordLabel,
                      prefixIcon: const Icon(Icons.key_rounded),
                      errorText: _wrongPassword ? l.readerPasswordWrong : null,
                      suffixIcon: IconButton(
                        tooltip: _obscure ? l.readerShowPassword : l.readerHidePassword,
                        icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  PremiumButton(
                    label: l.readerUnlock,
                    icon: _unlocking ? null : Icons.lock_open_rounded,
                    gradient: readerGradient,
                    onPressed: _unlocking ? null : _unlock,
                  ),
                  if (_unlocking) ...[
                    const SizedBox(height: 14),
                    const Center(
                      child: SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.4, color: readerAccent),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _errorView(AppLocalizations l) {
    final theme = Theme.of(context);
    final missing = _problem == ReaderOpenProblem.missing;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: theme.colorScheme.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Icon(
                missing ? Icons.search_off_rounded : Icons.broken_image_outlined,
                size: 38,
                color: theme.colorScheme.error,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              missing ? l.readerErrorMissing : l.readerErrorInvalid,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 24),
            PremiumButton(
              label: l.readerOpenAnother,
              icon: Icons.folder_open_rounded,
              gradient: readerGradient,
              expanded: false,
              onPressed: () async {
                final path = await pickPdfForReader();
                if (path != null && mounted) replaceInReader(context, path);
              },
            ),
          ],
        ),
      ),
    );
  }
}

// ── Small widgets ─────────────────────────────────────────────────────────

class _BarButton extends StatelessWidget {
  const _BarButton({required this.icon, required this.label, required this.onTap, this.active = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = active ? readerAccent : theme.colorScheme.onSurface;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: active ? readerAccent : theme.colorScheme.onSurfaceVariant, size: 24),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w700),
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

class _ThemeMenu extends StatelessWidget {
  const _ThemeMenu({required this.theme, required this.onSelected});

  final ReaderTheme theme;
  final ValueChanged<ReaderTheme> onSelected;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    String label(ReaderTheme t) => switch (t) {
      ReaderTheme.day => l.readerThemeDay,
      ReaderTheme.sepia => l.readerThemeSepia,
      ReaderTheme.night => l.readerThemeNight,
    };
    IconData icon(ReaderTheme t) => switch (t) {
      ReaderTheme.day => Icons.light_mode_rounded,
      ReaderTheme.sepia => Icons.coffee_rounded,
      ReaderTheme.night => Icons.dark_mode_rounded,
    };
    return PopupMenuButton<ReaderTheme>(
      tooltip: l.readerAppearance,
      icon: Icon(icon(theme)),
      initialValue: theme,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final t in ReaderTheme.values)
          PopupMenuItem(
            value: t,
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: readerPaperColor(t),
                    shape: BoxShape.circle,
                    border: Border.all(color: t == theme ? readerAccent : Colors.black26, width: t == theme ? 2.5 : 1),
                  ),
                  child: Icon(icon(t), size: 15, color: t == ReaderTheme.night ? Colors.white70 : Colors.black54),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(label(t))),
                if (t == theme) const Icon(Icons.check_rounded, color: readerAccent, size: 20),
              ],
            ),
          ),
      ],
    );
  }
}

/// "12 / 300" pill over the pages; tap to jump to a page. Shows a speaker
/// while that page is being read aloud.
class _PagePill extends StatelessWidget {
  const _PagePill({required this.controller, required this.total, required this.onTap, required this.speakingPage});

  final ReaderViewController controller;
  final int total;
  final VoidCallback onTap;
  final int speakingPage;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: controller.page,
      builder: (context, page, _) {
        final speaking = speakingPage >= 0;
        return Semantics(
          button: true,
          label: speaking ? l.readerReadingAloud(speakingPage + 1) : l.readerPageOf(page + 1, total),
          hint: l.readerGoToPage,
          excludeSemantics: true,
          child: Material(
            color: const Color(0xE6202230),
            shape: const StadiumBorder(),
            elevation: 3,
            shadowColor: Colors.black45,
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40, minWidth: 72),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (speaking) ...[
                        const Icon(Icons.graphic_eq_rounded, size: 18, color: Color(0xFFFF8CA0)),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        '${page + 1} / $total',
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A draggable handle on the end edge for flying through long documents.
/// It appears while scrolling and fades out shortly after.
class _FastScroller extends StatefulWidget {
  const _FastScroller({required this.controller, required this.total});

  final ReaderViewController controller;
  final int total;

  @override
  State<_FastScroller> createState() => _FastScrollerState();
}

class _FastScrollerState extends State<_FastScroller> {
  static const _handleHeight = 56.0;
  static const _handleWidth = 40.0;

  bool _visible = false;
  bool _dragging = false;
  double _dragFraction = 0;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.controller.fraction.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.controller.fraction.removeListener(_onScroll);
    _hide?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (_dragging) return;
    _hide = Timer(const Duration(milliseconds: 1600), () {
      if (mounted && !_dragging) setState(() => _visible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final track = constraints.maxHeight - _handleHeight - 16;
        if (track <= 40) return const SizedBox.shrink();
        return ValueListenableBuilder<double>(
          valueListenable: widget.controller.fraction,
          builder: (context, fraction, _) {
            final f = _dragging ? _dragFraction : fraction;
            final top = 8 + f * track;
            return Stack(
              children: [
                PositionedDirectional(
                  end: 0,
                  top: top,
                  child: IgnorePointer(
                    ignoring: !_visible,
                    child: AnimatedOpacity(
                      opacity: _visible ? 1 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_dragging)
                            ValueListenableBuilder<int>(
                              valueListenable: widget.controller.page,
                              builder: (_, page, _) => Container(
                                margin: const EdgeInsetsDirectional.only(end: 6),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: readerAccent,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '${page + 1}',
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16),
                                ),
                              ),
                            ),
                          Semantics(
                            label: l.readerScrollHandle,
                            slider: true,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onVerticalDragStart: (_) {
                                _hide?.cancel();
                                setState(() {
                                  _dragging = true;
                                  _dragFraction = fraction;
                                });
                              },
                              onVerticalDragUpdate: (d) {
                                setState(() => _dragFraction = (_dragFraction + d.delta.dy / track).clamp(0.0, 1.0));
                                widget.controller.jumpToFraction(_dragFraction);
                              },
                              onVerticalDragEnd: (_) {
                                setState(() => _dragging = false);
                                _scheduleHide();
                              },
                              onVerticalDragCancel: () {
                                setState(() => _dragging = false);
                                _scheduleHide();
                              },
                              child: SizedBox(
                                width: _handleWidth + 8,
                                height: _handleHeight,
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: Container(
                                    width: _handleWidth - 12,
                                    height: _handleHeight - 8,
                                    margin: const EdgeInsetsDirectional.only(end: 4),
                                    decoration: BoxDecoration(
                                      color: _dragging ? readerAccent : const Color(0xE6202230),
                                      borderRadius: BorderRadius.circular(14),
                                      boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
                                    ),
                                    child: const Icon(Icons.unfold_more_rounded, color: Colors.white, size: 20),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _GoToPageDialog extends StatefulWidget {
  const _GoToPageDialog({required this.current, required this.total});

  final int current;
  final int total;

  @override
  State<_GoToPageDialog> createState() => _GoToPageDialogState();
}

class _GoToPageDialogState extends State<_GoToPageDialog> {
  late double _value = (widget.current + 1).toDouble();
  late final _text = TextEditingController(text: '${widget.current + 1}');

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final n = int.tryParse(_text.text.trim()) ?? _value.round();
    Navigator.of(context).pop((n.clamp(1, widget.total)) - 1);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final total = widget.total;
    return AlertDialog(
      title: Text(l.readerGoToPage),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _text,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            textInputAction: TextInputAction.go,
            decoration: InputDecoration(
              labelText: l.readerPageNumber,
              helperText: '1 – $total',
            ),
            onChanged: (v) {
              final n = int.tryParse(v);
              if (n != null && n >= 1 && n <= total) setState(() => _value = n.toDouble());
            },
            onSubmitted: (_) => _submit(),
          ),
          if (total > 1) ...[
            const SizedBox(height: 12),
            Slider(
              value: _value.clamp(1, total.toDouble()),
              min: 1,
              max: total.toDouble(),
              divisions: total - 1 <= 1000 ? total - 1 : null,
              label: '${_value.round()}',
              activeColor: readerAccent,
              onChanged: (v) {
                setState(() => _value = v);
                _text.text = '${v.round()}';
              },
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(88, 48), backgroundColor: readerAccent),
          onPressed: _submit,
          child: Text(l.readerGo),
        ),
      ],
    );
  }
}

class _ToolsSheet extends StatelessWidget {
  const _ToolsSheet({required this.tools, required this.onPick});

  final List<ToolDefinition> tools;
  final ValueChanged<ToolDefinition> onPick;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 8, 16),
                child: Text(
                  l.readerToolsTitle,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              LayoutBuilder(
                builder: (context, c) {
                  final columns = c.maxWidth > 520 ? 4 : 3;
                  final width = c.maxWidth / columns;
                  return Wrap(
                    children: [
                      for (final tool in tools)
                        SizedBox(
                          width: width,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () => onPick(tool),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                              child: Column(
                                children: [
                                  ToolIcon(icon: tool.icon, colors: tool.colors, size: 48),
                                  const SizedBox(height: 8),
                                  Text(
                                    tool.title(l),
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
