import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:utility_toolbox/core/routing/app_routes.dart';
import 'package:utility_toolbox/core/services/ads_service.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/feature_badge.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/gradient_icon_badge.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/form_presets.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_logic.dart';
import 'package:utility_toolbox/features/compress_to_size/logic/target_search.dart';
import 'package:utility_toolbox/features/compress_to_size/services/compress_engine.dart';
import 'package:utility_toolbox/features/compress_to_size/widgets/cts_widgets.dart';
import 'package:utility_toolbox/features/compress_to_size/widgets/form_preset_sheet.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

const _toolId = 'compress_to_size';

/// Most photos handled in one go.
const _maxBatch = 10;

/// Exact sizes we accept (px).
const _minExactSide = 16;

/// Compress a photo (or several) or a PDF to a size limit such as 50 KB,
/// optionally with exact pixel dimensions or a form preset.
class CompressToSizeScreen extends ConsumerStatefulWidget {
  const CompressToSizeScreen({super.key, this.initialPath});

  /// A photo or a PDF handed over from "Open with" / another tool.
  final String? initialPath;

  @override
  ConsumerState<CompressToSizeScreen> createState() => _CompressToSizeScreenState();
}

enum _Phase { pick, loading, configure, working, result, error }

enum _Problem { open, locked, empty, failed }

class _CompressToSizeScreenState extends ConsumerState<CompressToSizeScreen> {
  _Phase _phase = _Phase.pick;
  _Problem? _problem;
  String? _lockedPath;

  Directory? _dir;
  CompressEngine? _engine;

  // Inputs.
  List<SourceImage> _images = const [];
  SourcePdf? _pdf;
  String _loadingText = '';

  // Target.
  int? _chip;
  bool _custom = false;
  final _customCtl = TextEditingController();
  SizeUnit _unit = SizeUnit.kb;
  FormPreset? _preset;

  // Exact dimensions.
  bool _exactOn = false;
  final _wCtl = TextEditingController();
  final _hCtl = TextEditingController();
  bool _keepAspect = true;
  FitMode _fit = FitMode.crop;
  bool _syncing = false;
  String _lastW = '', _lastH = '';
  bool _clean = false;

  // Work.
  CancelToken? _cancel;
  String _status = '';
  double? _progress;

  // Results.
  List<ImageResult> _results = const [];
  PdfResult? _pdfResult;
  int _sel = 0;
  ui.Image? _pdfBefore, _pdfAfter;
  bool _busy = false;

  /// Bumped for every new job so late results of an old one are dropped.
  int _job = 0;

  @override
  void initState() {
    super.initState();
    _customCtl.addListener(_refresh);
    _wCtl.addListener(() => _onDim(width: true));
    _hCtl.addListener(() => _onDim(width: false));
    final path = widget.initialPath;
    if (path != null && path.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _open([path]);
      });
    }
  }

  @override
  void dispose() {
    _job++;
    _cancel?.cancel();
    _customCtl.dispose();
    _wCtl.dispose();
    _hCtl.dispose();
    _disposePreviews();
    _dir?.delete(recursive: true).ignore();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _disposePreviews() {
    _pdfBefore?.dispose();
    _pdfAfter?.dispose();
    _pdfBefore = _pdfAfter = null;
  }

  // ── Target & dimensions state ──────────────────────────────────────────

  int get _largestInput => _pdf?.bytes ?? _images.fold<int>(0, (m, i) => i.bytes > m ? i.bytes : m);

  /// The form's upper limit (never exceeded).
  int? get _maxBytes {
    final preset = _preset;
    if (preset != null) return preset.maxBytes;
    if (_custom) {
      final v = parseAmount(_customCtl.text);
      return v == null ? null : toBytes(v, _unit);
    }
    return _chip;
  }

  /// The size we aim for (middle of a preset's range).
  int? get _aimBytes => _preset?.searchTargetBytes ?? _maxBytes;

  int? get _minBytes => _preset?.minBytes;

  String _limitLabel() => _preset?.rangeLabel ?? targetLabel(_maxBytes ?? 0);

  bool get _targetTooSmall => _maxBytes != null && _maxBytes! < minTargetBytes;

  ExactSize? get _exact {
    if (!_exactOn || _pdf != null) return null;
    final w = int.tryParse(_wCtl.text), h = int.tryParse(_hCtl.text);
    if (w == null || h == null) return null;
    if (w < _minExactSide || h < _minExactSide || w > maxExactSide || h > maxExactSide) return null;
    return ExactSize(w, h, _keepAspect && _images.length == 1 ? FitMode.crop : _fit);
  }

  bool get _dimsInvalid => _exactOn && _wCtl.text.isNotEmpty && _hCtl.text.isNotEmpty && _exact == null;

  bool get _canCompress => _aimBytes != null && !_targetTooSmall && (!_exactOn || _pdf != null || _exact != null);

  void _onDim({required bool width, bool force = false}) {
    if (_syncing) return;
    // Controllers also notify on cursor moves; react to text changes only.
    if (!force && _wCtl.text == _lastW && _hCtl.text == _lastH) return;
    _lastW = _wCtl.text;
    _lastH = _hCtl.text;
    final preset = _preset;
    if (preset != null &&
        preset.hasDimensions &&
        (_wCtl.text != '${preset.width}' || _hCtl.text != '${preset.height}')) {
      _preset = null;
    }
    if (_keepAspect && _images.length == 1) {
      final src = _images.first;
      final v = int.tryParse((width ? _wCtl : _hCtl).text);
      if (v != null && v > 0) {
        _setDims(
          width ? v : widthForHeight(src.width, src.height, v),
          width ? heightForWidth(src.width, src.height, v) : v,
          only: width ? _hCtl : _wCtl,
        );
      }
    }
    _refresh();
  }

  void _setDims(int w, int h, {TextEditingController? only}) {
    _syncing = true;
    if (only == null || only == _wCtl) _wCtl.text = '$w';
    if (only == null || only == _hCtl) _hCtl.text = '$h';
    _lastW = _wCtl.text;
    _lastH = _hCtl.text;
    _syncing = false;
  }

  void _applyPreset(FormPreset preset) {
    HapticFeedback.selectionClick();
    setState(() {
      _preset = preset;
      _custom = false;
      _chip = null;
      _clean = preset.isSignature;
      if (preset.hasDimensions) {
        _exactOn = true;
        _keepAspect = false;
        _fit = FitMode.crop;
        _setDims(preset.width!, preset.height!);
      } else {
        _exactOn = false;
      }
    });
  }

  void _clearPreset() => setState(() {
    _preset = null;
    _clean = false;
  });

  // ── Opening files ──────────────────────────────────────────────────────

  Future<void> _pickGallery() async {
    List<XFile> picked;
    try {
      picked = await ImagePicker().pickMultiImage(requestFullMetadata: false, limit: _maxBatch);
    } on PlatformException catch (e) {
      debugPrint('compress_to_size: gallery pick failed: $e');
      return;
    }
    if (picked.isEmpty || !mounted) return;
    await _open([for (final x in picked) x.path]);
  }

  Future<void> _pickCamera() async {
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: ImageSource.camera, requestFullMetadata: false);
    } on PlatformException catch (e) {
      debugPrint('compress_to_size: camera failed: $e');
      return;
    }
    if (picked == null || !mounted) return;
    await _open([picked.path]);
  }

  Future<void> _pickFiles() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'],
        allowMultiple: true,
      );
    } on PlatformException catch (e) {
      debugPrint('compress_to_size: file pick failed: $e');
      return;
    }
    final paths = [
      for (final f in result?.files ?? const <PlatformFile>[])
        if (f.path != null) f.path!,
    ];
    if (paths.isEmpty || !mounted) return;
    await _open(paths);
  }

  Future<CompressEngine> _freshEngine() async {
    final old = _dir;
    if (old != null) old.delete(recursive: true).ignore();
    final dir = _dir = await Directory.systemTemp.createTemp('compress_to_size_');
    return _engine = CompressEngine(dir);
  }

  Future<void> _open(List<String> paths) async {
    final job = ++_job;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    _disposePreviews();
    setState(() {
      _phase = _Phase.loading;
      _problem = null;
      _loadingText = l.ctsOpening;
      _images = const [];
      _pdf = null;
      _results = const [];
      _pdfResult = null;
      _preset = null;
      _clean = false;
    });

    try {
      final engine = await _freshEngine();
      final kinds = <String, FileKind>{};
      for (final path in paths) {
        try {
          kinds[path] = await CompressEngine.sniff(path);
        } catch (_) {
          kinds[path] = FileKind.unknown;
        }
      }
      final pdfs = paths.where((p) => kinds[p] == FileKind.pdf).toList();
      var imgs = paths.where((p) => kinds[p] != FileKind.pdf).toList();

      if (imgs.isEmpty && pdfs.isNotEmpty) {
        final pdf = await engine.openPdf(pdfs.first);
        if (!mounted || job != _job) return;
        setState(() {
          _pdf = pdf;
          _exactOn = false;
          _phase = _Phase.configure;
        });
        return;
      }

      final truncated = imgs.length > _maxBatch;
      if (truncated) imgs = imgs.take(_maxBatch).toList();
      final opened = <SourceImage>[];
      var skipped = pdfs.length;
      for (var i = 0; i < imgs.length; i++) {
        if (imgs.length > 1) {
          setState(() => _loadingText = l.ctsOpeningN(i + 1, imgs.length));
        }
        try {
          opened.add(await engine.openImage(imgs[i], kinds[imgs[i]]!));
        } catch (e) {
          debugPrint('compress_to_size: could not open ${imgs[i]}: $e');
          skipped++;
        }
        if (!mounted || job != _job) return;
      }
      if (opened.isEmpty) throw const UnreadableFileException();
      setState(() {
        _images = opened;
        _phase = _Phase.configure;
        if (_exactOn && _wCtl.text.isEmpty && opened.length == 1) {
          _setDims(opened.first.width, opened.first.height);
        }
      });
      if (truncated) messenger.showSnackBar(SnackBar(content: Text(l.ctsBatchLimit(_maxBatch))));
      if (skipped > 0) messenger.showSnackBar(SnackBar(content: Text(l.ctsSomeSkipped(skipped))));
    } on EncryptedPdfException {
      if (mounted && job == _job) _fail(_Problem.locked, lockedPath: paths.first);
    } on EmptyPdfException {
      if (mounted && job == _job) _fail(_Problem.empty);
    } catch (e) {
      debugPrint('compress_to_size: open failed: $e');
      if (mounted && job == _job) _fail(_Problem.open);
    }
  }

  void _fail(_Problem problem, {String? lockedPath}) => setState(() {
    _phase = _Phase.error;
    _problem = problem;
    _lockedPath = lockedPath;
  });

  // ── Compressing ────────────────────────────────────────────────────────

  Future<void> _run() async {
    final engine = _engine, aim = _aimBytes, max = _maxBytes;
    if (engine == null || aim == null || max == null || !_canCompress) return;
    FocusScope.of(context).unfocus();
    final l = AppLocalizations.of(context);
    final job = ++_job;
    final cancel = _cancel = CancelToken();
    _disposePreviews();
    setState(() {
      _phase = _Phase.working;
      _status = l.ctsWorkingPhoto;
      _progress = null;
      _sel = 0;
    });

    try {
      final pdf = _pdf;
      if (pdf != null) {
        final result = await engine.compressPdf(
          pdf,
          targetBytes: aim,
          confirmRaster: () => _confirmRaster(max),
          onProgress: (pr) {
            if (!mounted || job != _job) return;
            setState(() {
              _progress = pr.fraction;
              _status = switch (pr.stage) {
                PdfStage.optimizing => l.ctsPdfOptimizing,
                PdfStage.rendering => l.ctsPdfRendering(pr.done.clamp(1, pr.total), pr.total),
                PdfStage.searching => l.ctsPdfSearching,
                PdfStage.building => l.ctsPdfBuilding(pr.done.clamp(1, pr.total), pr.total),
              };
            });
          },
          cancel: cancel,
        );
        if (!mounted || job != _job) return;
        setState(() {
          _pdfResult = result;
          _phase = _Phase.result;
        });
        unawaited(_renderPdfPreviews(pdf.data, result.file, job));
      } else {
        final out = <ImageResult>[];
        for (var i = 0; i < _images.length; i++) {
          if (_images.length > 1) {
            setState(() {
              _status = l.ctsWorkingPhotoN(i + 1, _images.length);
              _progress = i / _images.length;
            });
          }
          out.add(
            await engine.compressImage(
              _images[i],
              targetBytes: aim,
              maxBytes: max,
              minBytes: _minBytes,
              exact: _exact,
              cleanSignature: _clean && _preset?.isSignature == true,
              cancel: cancel,
            ),
          );
          if (!mounted || job != _job) return;
        }
        setState(() {
          _results = out;
          _phase = _Phase.result;
        });
      }
      HapticFeedback.lightImpact();
    } on SearchCancelled {
      if (mounted && job == _job) setState(() => _phase = _Phase.configure);
    } catch (e) {
      debugPrint('compress_to_size: compression failed: $e');
      if (mounted && job == _job) _fail(_Problem.failed);
    }
  }

  void _stop() {
    _cancel?.cancel();
    _job++;
    setState(() => _phase = _Phase.configure);
  }

  Future<bool> _confirmRaster(int max) async {
    if (!mounted) return false;
    final l = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.image_outlined, color: ctsWarning, size: 32),
        title: Text(l.ctsRasterTitle),
        content: Text(l.ctsRasterBody(targetLabel(max))),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctsAccent, minimumSize: const Size(64, 48)),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.ctsRasterContinue),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _renderPdfPreviews(Uint8List original, File result, int job) async {
    Future<ui.Image?> first(Uint8List bytes) async {
      try {
        await for (final page in Printing.raster(bytes, pages: const [0], dpi: 110)) {
          return await page.toImage();
        }
      } catch (e) {
        debugPrint('compress_to_size: preview failed: $e');
      }
      return null;
    }

    final before = await first(original);
    final after = await first(await result.readAsBytes());
    if (!mounted || job != _job) {
      before?.dispose();
      after?.dispose();
      return;
    }
    setState(() {
      _pdfBefore = before;
      _pdfAfter = after;
    });
  }

  // ── Saving & sharing ───────────────────────────────────────────────────

  String _nameFor(String path, {String fallback = 'photo'}) => outputBaseName(path, _maxBytes ?? 0, fallback: fallback);

  Future<void> _save() async {
    if (_busy) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String? message;
    var ok = false;
    try {
      final pdf = _pdfResult;
      if (pdf != null) {
        final outcome = await FileUtils.saveToDownloads(
          sourcePath: pdf.file.path,
          fileName: _nameFor(_pdf!.path, fallback: 'document'),
          ext: 'pdf',
          toolId: _toolId,
        );
        ok = true;
        if (outcome == SaveOutcome.downloaded) message = l.commonSavedToDownloads;
      } else {
        var saved = 0;
        for (final r in _results) {
          final done = await FileUtils.saveImageToGallery(
            bytes: r.bytes,
            fileName: '${_nameFor(r.source.path)}.${r.extension}',
            mimeType: r.mimeType,
            toolId: _toolId,
          );
          if (done) saved++;
        }
        ok = saved > 0;
        message = !ok
            ? l.commonSaveFailed
            : _results.length > 1
            ? l.ctsSavedCount(saved)
            : l.commonSavedToGallery;
      }
    } catch (e) {
      debugPrint('compress_to_size: save failed: $e');
      message = l.commonSaveFailed;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (message != null) messenger.showSnackBar(SnackBar(content: Text(message)));
    if (ok) await ref.read(adsServiceProvider).showInterstitialIfAllowed();
  }

  Future<void> _share() async {
    if (_busy) return;
    final dir = _dir;
    if (dir == null) return;
    setState(() => _busy = true);
    try {
      final pdf = _pdfResult;
      final files = <XFile>[];
      if (pdf != null) {
        files.add(XFile(pdf.file.path, mimeType: 'application/pdf'));
      } else {
        final out = await Directory(p.join(dir.path, 'share_${DateTime.now().millisecondsSinceEpoch}')).create();
        for (final r in _results) {
          final f = File(p.join(out.path, '${_nameFor(r.source.path)}.${r.extension}'));
          await f.writeAsBytes(r.bytes, flush: true);
          files.add(XFile(f.path, mimeType: r.mimeType));
        }
      }
      await Share.shareXFiles(files);
    } catch (e) {
      debugPrint('compress_to_size: share failed: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  void _changeTarget() {
    _disposePreviews();
    setState(() {
      _results = const [];
      _pdfResult = null;
      _phase = _Phase.configure;
    });
  }

  void _startOver() {
    _job++;
    _disposePreviews();
    setState(() {
      _phase = _Phase.pick;
      _images = const [];
      _pdf = null;
      _results = const [];
      _pdfResult = null;
      _preset = null;
      _clean = false;
    });
  }

  // ── UI ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PopScope(
      canPop: _phase != _Phase.working,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _phase == _Phase.working) _stop();
      },
      child: ToolScaffold(
        title: l.toolCompressToSizeTitle,
        accentColor: ctsAccent,
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: KeyedSubtree(
            key: ValueKey(_phase),
            child: switch (_phase) {
              _Phase.pick => _buildPick(l),
              _Phase.loading => _buildBusy(l, _loadingText, null, cancellable: false),
              _Phase.configure => _buildConfigure(l),
              _Phase.working => _buildBusy(l, _status, _progress, cancellable: true),
              _Phase.result => _buildResult(l),
              _Phase.error => _buildError(l),
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPick(AppLocalizations l) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 24),
      children: [
        GlassCard(
          accentColor: ctsAccent,
          padding: const EdgeInsetsDirectional.fromSTEB(20, 24, 20, 20),
          child: Column(
            children: [
              const GradientIconBadge(icon: Icons.compress_rounded, gradient: ctsGradient, size: 72, iconSize: 34),
              const SizedBox(height: 16),
              Text(
                l.ctsPickTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                l.ctsPickBody,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.45),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final size in const [20, 50, 100])
                    FeatureBadge(icon: Icons.check_circle_rounded, label: '$size KB', accent: ctsAccent),
                  FeatureBadge(icon: Icons.wifi_off_rounded, label: l.ctsBadgeOffline, accent: ctsAccent),
                ],
              ),
              const SizedBox(height: 22),
              PremiumButton(
                label: l.ctsPickPhotos,
                icon: Icons.photo_library_rounded,
                gradient: ctsGradient,
                onPressed: _pickGallery,
              ),
              const SizedBox(height: 12),
              PremiumOutlineButton(
                label: l.commonCamera,
                icon: Icons.photo_camera_rounded,
                accent: ctsAccent,
                onPressed: _pickCamera,
              ),
              const SizedBox(height: 12),
              PremiumOutlineButton(
                label: l.ctsPickPdf,
                icon: Icons.upload_file_rounded,
                accent: ctsAccent,
                onPressed: _pickFiles,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        CtsNote(text: l.ctsPrivacyNote, icon: Icons.lock_outline_rounded),
      ],
    );
  }

  Widget _buildBusy(AppLocalizations l, String text, double? progress, {required bool cancellable}) {
    final theme = Theme.of(context);
    final single = _images.length == 1 ? _images.first : null;
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(24, 40, 24, 24),
      children: [
        Center(
          child: SizedBox.square(
            dimension: 132,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.square(
                  dimension: 132,
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 5,
                    color: ctsAccent,
                    backgroundColor: ctsAccent.withValues(alpha: 0.12),
                  ),
                ),
                if (single != null)
                  Opacity(opacity: 0.85, child: CtsThumb(path: single.basePath, size: 96, radius: 48))
                else if (_pdf != null)
                  const CtsPdfTile(size: 72)
                else
                  const Icon(Icons.compress_rounded, size: 48, color: ctsAccent),
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
        Semantics(
          liveRegion: true,
          child: Text(text, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
        ),
        if (progress != null) ...[
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              color: ctsAccent,
              backgroundColor: ctsAccent.withValues(alpha: 0.12),
            ),
          ),
        ],
        if (cancellable) ...[
          const SizedBox(height: 28),
          Center(
            child: PremiumOutlineButton(
              label: l.commonCancel,
              icon: Icons.close_rounded,
              accent: ctsAccent,
              expanded: false,
              onPressed: _stop,
            ),
          ),
        ],
      ],
    );
  }

  Widget _sourceCard(AppLocalizations l, {VoidCallback? onChange}) {
    final pdf = _pdf;
    if (pdf != null) {
      return CtsSourceCard(
        leading: const CtsPdfTile(),
        title: p.basename(pdf.path),
        subtitle: l.ctsPdfInfo(formatBytes(pdf.bytes), pdf.pageCount),
        onChange: onChange,
      );
    }
    if (_images.length == 1) {
      final img = _images.first;
      return CtsSourceCard(
        leading: CtsThumb(path: img.basePath),
        title: p.basename(img.path),
        subtitle: '${formatBytes(img.bytes)} · ${img.width} × ${img.height} px',
        onChange: onChange,
      );
    }
    final total = _images.fold<int>(0, (s, i) => s + i.bytes);
    return CtsSourceCard(
      leading: CtsThumbStack(paths: [for (final i in _images) i.basePath]),
      title: l.ctsPhotosCount(_images.length),
      subtitle: l.ctsPhotosTotal(formatBytes(total)),
      onChange: onChange,
    );
  }

  Widget _buildConfigure(AppLocalizations l) {
    final theme = Theme.of(context);
    final isPdf = _pdf != null;
    final max = _maxBytes;
    final preset = _preset;
    String? targetError, targetInfo;
    if (_targetTooSmall) {
      targetError = l.ctsCustomTooSmall;
    } else if (max != null && preset == null && !_exactOn && _largestInput <= max) {
      targetInfo = l.ctsAlreadySmaller;
    }
    final aim = _aimBytes;

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 28),
      children: [
        _sourceCard(l, onChange: () => setState(() => _phase = _Phase.pick)),
        const SizedBox(height: 14),

        // Form presets.
        if (!isPdf) ...[_presetCard(l, preset), const SizedBox(height: 14)],

        // Target size.
        GlassCard(
          accentColor: ctsAccent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CtsSectionTitle(title: l.ctsTargetTitle, hint: l.ctsTargetHint, icon: Icons.straighten_rounded),
              const SizedBox(height: 14),
              CtsTargetPicker(
                chips: chipsFor(_largestInput),
                selected: preset == null ? _chip : null,
                custom: _custom && preset == null,
                onChip: (c) => setState(() {
                  _chip = c;
                  _custom = false;
                  _preset = null;
                }),
                onCustom: () => setState(() {
                  _custom = true;
                  _preset = null;
                }),
                controller: _customCtl,
                unit: _unit,
                onUnit: (u) => setState(() => _unit = u),
                error: targetError,
                info: targetInfo,
              ),
            ],
          ),
        ),

        // Exact dimensions (photos only).
        if (!isPdf) ...[
          const SizedBox(height: 14),
          GlassCard(
            accentColor: ctsAccent,
            padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 14),
            // Own Material so the switch tiles' ink isn't hidden by the card.
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: _exactOn,
                    activeTrackColor: ctsAccent,
                    secondary: const Icon(Icons.photo_size_select_large_rounded, color: ctsAccent),
                    title: Text(
                      l.ctsExactTitle,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    subtitle: Text(l.ctsExactHint),
                    onChanged: (v) => setState(() {
                      _exactOn = v;
                      if (!v && preset != null && preset.hasDimensions) _preset = null;
                      if (v && _wCtl.text.isEmpty && _images.length == 1) {
                        _setDims(_images.first.width, _images.first.height);
                      }
                    }),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    alignment: AlignmentDirectional.topStart,
                    child: !_exactOn
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsetsDirectional.only(top: 6),
                            child: CtsDimensionEditor(
                              widthCtl: _wCtl,
                              heightCtl: _hCtl,
                              keepAspect: _keepAspect,
                              showKeepAspect: _images.length == 1,
                              onKeepAspect: (v) => setState(() {
                                _keepAspect = v;
                                final w = int.tryParse(_wCtl.text);
                                if (v && w != null && _images.length == 1) {
                                  final s = _images.first;
                                  _setDims(w, heightForWidth(s.width, s.height, w), only: _hCtl);
                                  _onDim(width: true, force: true);
                                }
                              }),
                              fit: _fit,
                              onFit: (f) => setState(() => _fit = f),
                              onPreset: (d) => setState(() {
                                _keepAspect = false;
                                _setDims(d.width, d.height);
                                _onDim(width: true, force: true);
                              }),
                              error: _dimsInvalid ? l.ctsDimsInvalid : null,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],

        const SizedBox(height: 14),
        if (isPdf)
          CtsNote(text: l.ctsPdfNote, icon: Icons.text_snippet_outlined)
        else if (_images.any((i) => i.hadTransparency))
          CtsNote(text: l.ctsTransparentNote, icon: Icons.layers_clear_outlined),
        const SizedBox(height: 18),
        PremiumButton(
          label: aim == null ? l.ctsChooseTarget : l.ctsCompressTo(_limitLabel()),
          icon: Icons.compress_rounded,
          gradient: ctsGradient,
          onPressed: _canCompress ? _run : null,
        ),
      ],
    );
  }

  Widget _presetCard(AppLocalizations l, FormPreset? preset) {
    final theme = Theme.of(context);
    Future<void> open() async {
      final chosen = await showFormPresetSheet(context);
      if (chosen != null && mounted) _applyPreset(chosen);
    }

    if (preset == null) {
      return GlassCard(
        accentColor: ctsAccent,
        padding: EdgeInsets.zero,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: open,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 12, 14),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(gradient: ctsGradient, borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.assignment_ind_rounded, color: Colors.white),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l.ctsPresetsButton,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l.ctsPresetsHint,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return GlassCard(
      accentColor: ctsAccent,
      border: Border.all(color: ctsAccent.withValues(alpha: 0.6), width: 1.6),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 6, 12),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(preset.country.flag, style: const TextStyle(fontSize: 26)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        presetTitle(l, preset),
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      Text(
                        presetFacts(preset),
                        style: theme.textTheme.bodyMedium?.copyWith(color: ctsAccent, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                IconButton(tooltip: l.ctsPresetsButton, icon: const Icon(Icons.swap_horiz_rounded), onPressed: open),
                IconButton(tooltip: l.ctsClearPreset, icon: const Icon(Icons.close_rounded), onPressed: _clearPreset),
              ],
            ),
            if (preset.isSignature)
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsetsDirectional.only(end: 10),
                value: _clean,
                activeTrackColor: ctsAccent,
                onChanged: (v) => setState(() => _clean = v),
                title: Text(
                  l.ctsCleanSignature,
                  style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(l.ctsCleanSignatureHint),
              ),
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6, end: 10),
              child: CtsNote(text: l.ctsPresetsNotice, icon: Icons.campaign_outlined, color: ctsWarning),
            ),
          ],
        ),
      ),
    );
  }

  // ── Result ─────────────────────────────────────────────────────────────

  Widget _badgeFor(
    AppLocalizations l, {
    required bool asIs,
    required bool fits,
    required bool belowMin,
    required int size,
  }) {
    final limit = _limitLabel();
    if (asIs) return CtsResultBadge(ok: true, title: l.ctsAlreadyUnder(limit), body: l.ctsAlreadyUnderBody);
    if (belowMin) {
      return CtsResultBadge(ok: false, title: l.ctsBelowMin(targetLabel(_minBytes ?? 0)), body: l.ctsBelowMinBody);
    }
    if (!fits) {
      return CtsResultBadge(ok: false, title: l.ctsNotReached(limit), body: l.ctsNotReachedBody(formatBytes(size)));
    }
    return CtsResultBadge(ok: true, title: _preset != null ? l.ctsWithinRange(limit) : l.ctsUnderBadge(limit));
  }

  Widget _buildResult(AppLocalizations l) {
    final pdf = _pdfResult;
    final children = <Widget>[];

    if (pdf != null) {
      final src = _pdf!;
      final saved = percentSaved(src.bytes, pdf.size);
      children.addAll([
        _badgeFor(l, asIs: pdf.asIs, fits: pdf.fits, belowMin: false, size: pdf.size),
        const SizedBox(height: 14),
        CtsStatsCard(
          before: formatBytes(src.bytes),
          after: formatBytes(pdf.size),
          saved: pdf.asIs || saved == 0 ? null : l.ctsSmaller(saved),
          details: [
            (Icons.description_outlined, l.ctsPdfPages(pdf.pageCount)),
            if (!pdf.asIs)
              pdf.rasterised ? (Icons.image_outlined, l.ctsTextImages) : (Icons.text_fields_rounded, l.ctsTextKept),
          ],
        ),
        const SizedBox(height: 14),
        GlassCard(
          accentColor: ctsAccent,
          child: CtsPreview(
            before: ctsRawImage(_pdfBefore),
            after: ctsRawImage(_pdfAfter),
            beforeLabel: '${l.ctsBefore} · ${formatBytes(src.bytes)}',
            afterLabel: '${l.ctsAfter} · ${formatBytes(pdf.size)}',
          ),
        ),
      ]);
    } else if (_results.isNotEmpty) {
      final sel = _sel.clamp(0, _results.length - 1);
      final r = _results[sel];
      if (_results.length > 1) {
        final good = _results.where((x) => x.fits && !x.belowMin).length;
        children.addAll([
          CtsResultBadge(ok: good == _results.length, title: l.ctsBatchSummary(good, _results.length, _limitLabel())),
          const SizedBox(height: 12),
          _resultStrip(l),
          const SizedBox(height: 12),
        ]);
      }
      final saved = percentSaved(r.source.bytes, r.bytes.length);
      final dimsChanged = r.width != r.source.width || r.height != r.source.height;
      children.addAll([
        _badgeFor(l, asIs: r.asIs, fits: r.fits, belowMin: r.belowMin, size: r.bytes.length),
        const SizedBox(height: 14),
        CtsStatsCard(
          before: formatBytes(r.source.bytes),
          after: formatBytes(r.bytes.length),
          saved: r.asIs || saved == 0 ? null : l.ctsSmaller(saved),
          details: [
            (
              Icons.aspect_ratio_rounded,
              dimsChanged
                  ? '${r.source.width} × ${r.source.height}  →  ${r.width} × ${r.height} px'
                  : '${r.width} × ${r.height} px',
            ),
            (Icons.insert_drive_file_outlined, r.extension.toUpperCase()),
          ],
        ),
        const SizedBox(height: 14),
        GlassCard(
          accentColor: ctsAccent,
          child: CtsPreview(
            key: ValueKey(sel),
            before: ctsFileImage(r.source.basePath),
            after: ctsMemoryImage(r.bytes),
            beforeLabel: '${l.ctsBefore} · ${formatBytes(r.source.bytes)}',
            afterLabel: '${l.ctsAfter} · ${formatBytes(r.bytes.length)}',
          ),
        ),
      ]);
    }

    final multi = _results.length > 1;
    final saveLabel = _pdfResult != null
        ? l.ctsSavePdf
        : multi
        ? l.ctsSaveAll(_results.length)
        : l.ctsSavePhoto;
    final bigText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final save = PremiumButton(
      label: saveLabel,
      icon: _pdfResult != null ? Icons.download_rounded : Icons.save_alt_rounded,
      gradient: ctsGradient,
      onPressed: _busy ? null : _save,
    );
    final share = PremiumOutlineButton(
      label: multi ? l.ctsShareAll : l.commonShare,
      icon: Icons.share_rounded,
      accent: ctsAccent,
      onPressed: _busy ? null : _share,
    );

    children.addAll([
      const SizedBox(height: 18),
      if (bigText) ...[
        save,
        const SizedBox(height: 10),
        share,
      ] else
        Row(
          children: [
            Expanded(flex: 3, child: save),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: share),
          ],
        ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        children: [
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: ctsAccent, minimumSize: const Size(48, 48)),
            onPressed: _busy ? null : _changeTarget,
            icon: const Icon(Icons.tune_rounded),
            label: Text(l.ctsChangeTarget),
          ),
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: ctsAccent, minimumSize: const Size(48, 48)),
            onPressed: _busy ? null : _startOver,
            icon: const Icon(Icons.add_photo_alternate_outlined),
            label: Text(l.ctsNewFile),
          ),
        ],
      ),
    ]);

    return ListView(padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 28), children: children);
  }

  Widget _resultStrip(AppLocalizations l) {
    return SizedBox(
      height: 76,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _results.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final r = _results[i];
          final ok = r.fits && !r.belowMin;
          final selected = i == _sel;
          return Semantics(
            button: true,
            selected: selected,
            label: '${l.ctsPhotoN(i + 1)}, ${formatBytes(r.bytes.length)}',
            excludeSemantics: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setState(() => _sel = i),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: selected ? ctsAccent : Colors.transparent, width: 2.5),
                ),
                child: Stack(
                  children: [
                    CtsThumb(path: r.source.basePath, size: 64),
                    PositionedDirectional(
                      bottom: 3,
                      end: 3,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: ok ? ctsAccent : ctsWarning,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: Icon(
                          ok ? Icons.check_rounded : Icons.priority_high_rounded,
                          size: 13,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildError(AppLocalizations l) {
    final theme = Theme.of(context);
    final problem = _problem ?? _Problem.failed;
    final (icon, text) = switch (problem) {
      _Problem.open => (Icons.broken_image_outlined, l.ctsErrorOpen),
      _Problem.locked => (Icons.lock_outline_rounded, l.ctsErrorLocked),
      _Problem.empty => (Icons.description_outlined, l.ctsErrorEmpty),
      _Problem.failed => (Icons.error_outline_rounded, l.ctsErrorFailed),
    };
    final locked = _lockedPath;
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(24, 40, 24, 24),
      children: [
        Center(
          child: Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: theme.colorScheme.error.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(26),
            ),
            child: Icon(icon, size: 40, color: theme.colorScheme.error),
          ),
        ),
        const SizedBox(height: 20),
        Semantics(
          liveRegion: true,
          child: Text(text, textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(height: 1.45)),
        ),
        const SizedBox(height: 28),
        if (problem == _Problem.locked && locked != null) ...[
          PremiumButton(
            label: l.toolUnlockPdfTitle,
            icon: Icons.lock_open_rounded,
            gradient: ctsGradient,
            onPressed: () => context.push(
              AppRoutes.pdfUnlock,
              extra: ToolInput(paths: [locked], kind: InputKind.pdf),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (problem == _Problem.failed && (_images.isNotEmpty || _pdf != null)) ...[
          PremiumButton(label: l.commonRetry, icon: Icons.refresh_rounded, gradient: ctsGradient, onPressed: _run),
          const SizedBox(height: 12),
        ],
        PremiumOutlineButton(
          label: l.ctsChooseAnother,
          icon: Icons.folder_open_rounded,
          accent: ctsAccent,
          onPressed: _startOver,
        ),
      ],
    );
  }
}
