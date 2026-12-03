import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mlkit_subject_segmentation/google_mlkit_subject_segmentation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/ads_service.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/feature_badge.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/gradient_icon_badge.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/bg_remover/bg_remover_logic.dart'
    show CutoutJob, PrepareJob, cutoutInIsolate, fitLongSide, prepareInIsolate, sampleSizeFor;
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_presets.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_render.dart';
import 'package:utility_toolbox/features/passport_photo/widgets/passport_frame_view.dart';
import 'package:utility_toolbox/features/passport_photo/widgets/passport_photo_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Passport & ID photo maker: choose a size → line the face up with the
/// guides → swap the background (on-device ML Kit subject segmentation, the
/// same as Remove Background) → save the exact-size photo or a print sheet.
///
/// Editing works on a ≤2048 px working copy and GPU transforms; only saving
/// resamples pixels, in an isolate.
class PassportPhotoScreen extends ConsumerStatefulWidget {
  const PassportPhotoScreen({super.key, this.initialPath});

  final String? initialPath;

  @override
  ConsumerState<PassportPhotoScreen> createState() => _PassportPhotoScreenState();
}

enum _Step { size, align, background, save }

enum _Load { none, preparing, ready, failed }

enum _Seg { idle, running, downloading, ready, noPerson, notReady, failed }

class _PassportPhotoScreenState extends ConsumerState<PassportPhotoScreen> with SingleTickerProviderStateMixin {
  static const _accent = Color(0xFF6C5CE7);
  static const _toolId = 'passport_photo';
  static const _prefsKey = 'passport_photo_last_preset_v1';
  static const _previewLongSide = 1600;
  static const _maxAutoRetries = 12;
  static const _retryDelay = Duration(seconds: 5);

  _Step _step = _Step.size;
  PhotoPreset? _preset;
  PhotoPreset? _lastUsed;
  final _search = TextEditingController();
  String _query = '';

  // Photo.
  _Load _load = _Load.none;
  Directory? _workDir;
  String? _preparedPath;
  int _srcW = 0, _srcH = 0;
  ui.Image? _original;

  // Segmentation.
  _Seg _seg = _Seg.idle;
  SubjectSegmenter? _segmenter;
  Uint8List? _alpha;
  ui.Image? _cutout;
  HeadEstimate? _head;
  int _autoRetries = 0;
  Timer? _retryTimer;

  // Edit state.
  final _transform = ValueNotifier<EditTransform>(EditTransform.identity);
  bool _userMoved = false;
  late final AnimationController _fitAnim;
  EditTransform _animFrom = EditTransform.identity, _animTo = EditTransform.identity;
  PhotoBg _bg = PhotoBg.white;
  double _brightness = 0, _contrast = 1;
  bool _comparing = false;

  // Output.
  bool _rendering = false;
  bool _renderFailed = false;
  Uint8List? _photoBytes;
  MemoryImage? _photoImage;
  int? _photoKey;
  File? _photoFile;
  SheetPaper _paper = SheetPaper.photo4x6;
  int? _copies;
  String? _busy; // which output action is running

  /// Bumped for every new photo so late results of an old one are dropped.
  int _job = 0;

  @override
  void initState() {
    super.initState();
    _fitAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 420))
      ..addListener(() {
        final t = Curves.easeOutCubic.transform(_fitAnim.value);
        _transform.value = EditTransform.lerp(_animFrom, _animTo, t);
      });
    _restoreLastPreset();
    final path = widget.initialPath;
    if (path != null && path.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadPhoto(path);
      });
    }
  }

  @override
  void dispose() {
    _job++;
    _retryTimer?.cancel();
    _fitAnim.dispose();
    _transform.dispose();
    _search.dispose();
    _segmenter?.close().ignore();
    _original?.dispose();
    _cutout?.dispose();
    final dir = _workDir;
    if (dir != null) dir.delete(recursive: true).ignore();
    super.dispose();
  }

  Future<void> _restoreLastPreset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = PhotoPreset.fromStorageKey(prefs.getString(_prefsKey));
      if (mounted && last != null) setState(() => _lastUsed = last);
    } catch (e) {
      debugPrint('Passport photo: could not read last preset: $e');
    }
  }

  Future<void> _rememberPreset(PhotoPreset preset) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, preset.storageKey);
    } catch (_) {}
  }

  // ── Navigation ──────────────────────────────────────────────────────────

  bool get _photoReady => _load == _Load.ready && _original != null;

  bool _canGo(_Step s) => switch (s) {
    _Step.size => true,
    _Step.align => _preset != null,
    _Step.background || _Step.save => _preset != null && _photoReady,
  };

  void _goTo(_Step s) {
    if (!_canGo(s)) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _step = s;
      _comparing = false;
    });
    if (s == _Step.save) _renderPhoto();
  }

  void _back() {
    if (_step == _Step.size) {
      Navigator.of(context).maybePop();
    } else {
      _goTo(_Step.values[_step.index - 1]);
    }
  }

  void _selectPreset(PhotoPreset preset) {
    final changed = preset.spec != _preset?.spec;
    setState(() {
      _preset = preset;
      _lastUsed = preset;
      if (changed) _invalidateOutput();
    });
    _rememberPreset(preset);
    if (changed && !_userMoved) _autoFit(animate: false);
    _goTo(_Step.align);
  }

  // ── Photo pipeline ──────────────────────────────────────────────────────

  Future<void> _pick(ImageSource source) async {
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: source, requestFullMetadata: false);
    } on PlatformException catch (e) {
      debugPrint('Image pick failed: $e');
      return;
    }
    if (picked == null || !mounted) return;
    await _loadPhoto(picked.path);
  }

  void _resetPhoto() {
    _retryTimer?.cancel();
    _fitAnim.stop();
    _preparedPath = null;
    _original?.dispose();
    _original = null;
    _cutout?.dispose();
    _cutout = null;
    _alpha = null;
    _head = null;
    _seg = _Seg.idle;
    _autoRetries = 0;
    _userMoved = false;
    _transform.value = EditTransform.identity;
    _brightness = 0;
    _contrast = 1;
    _invalidateOutput();
  }

  Future<void> _loadPhoto(String path) async {
    final job = ++_job;
    setState(() {
      _resetPhoto();
      _load = _Load.preparing;
      if (_step == _Step.background || _step == _Step.save) _step = _Step.align;
    });
    try {
      final old = _workDir;
      if (old != null) old.delete(recursive: true).ignore();
      final dir = _workDir = await Directory.systemTemp.createTemp('passport_photo_');
      final bytes = await _readDownscaled(path);
      final prepared = p.join(dir.path, 'source.jpg');
      final size = await compute(prepareInIsolate, PrepareJob(bytes, prepared));
      final original = await _decodePreview(await File(prepared).readAsBytes(), size.width, size.height);
      if (!mounted || job != _job) {
        original.dispose();
        return;
      }
      setState(() {
        _preparedPath = prepared;
        _srcW = size.width;
        _srcH = size.height;
        _original = original;
        _load = _Load.ready;
      });
    } catch (e) {
      debugPrint('Passport photo: could not open $path: $e');
      if (mounted && job == _job) setState(() => _load = _Load.failed);
      return;
    }
    await _segment(job);
  }

  /// Native, EXIF-aware decode + downscale (fast, handles HEIC and 50 MP
  /// photos); falls back to the raw file for formats it can't read.
  Future<Uint8List> _readDownscaled(String path) async {
    var sample = 1;
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      sample = sampleSizeFor(descriptor.width, descriptor.height);
      descriptor.dispose();
      buffer.dispose();
    } catch (_) {}
    try {
      final out = await FlutterImageCompress.compressWithFile(
        path,
        minWidth: 1536,
        minHeight: 1536,
        inSampleSize: sample,
        quality: 95,
        format: CompressFormat.jpeg,
      );
      if (out != null && out.isNotEmpty) return out;
    } catch (e) {
      debugPrint('Native downscale failed, decoding in Dart: $e');
    }
    return File(path).readAsBytes();
  }

  static Future<ui.Image> _decodePreview(Uint8List encoded, int width, int height) async {
    final size = fitLongSide(width, height, max: _previewLongSide);
    final codec = await ui.instantiateImageCodec(encoded, targetWidth: size.width, targetHeight: size.height);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  static Future<ui.Image> _imageFromPixels(Uint8List rgba, int w, int h, int tw, int th) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, done.complete, targetWidth: tw, targetHeight: th);
    return done.future;
  }

  Future<void> _segment(int job) async {
    final prepared = _preparedPath;
    if (prepared == null) return;
    setState(() => _seg = _autoRetries > 0 ? _Seg.downloading : _Seg.running);
    try {
      final segmenter = _segmenter ??= SubjectSegmenter(
        options: SubjectSegmenterOptions(
          enableForegroundBitmap: false,
          enableForegroundConfidenceMask: true,
          enableMultipleSubjects: SubjectResultOptions(enableConfidenceMask: false, enableSubjectBitmap: false),
        ),
      );
      final result = await segmenter.processImage(InputImage.fromFilePath(prepared));
      if (!mounted || job != _job) return;
      final raw = result.foregroundConfidenceMask;
      if (raw == null || raw.length != _srcW * _srcH) {
        throw StateError('mask ${raw?.length} for $_srcW×$_srcH');
      }
      final mask = raw is Float32List ? raw : Float32List.fromList(raw);
      final cut = await compute(cutoutInIsolate, CutoutJob(prepared, mask, _srcW, _srcH));
      if (!mounted || job != _job) return;
      if (!cut.found) {
        setState(() => _seg = _Seg.noPerson);
        return;
      }
      final head = await compute(_estimateHeadJob, (cut.alpha, cut.width, cut.height));
      final preview = fitLongSide(cut.width, cut.height, max: _previewLongSide);
      final image = await _imageFromPixels(cut.previewRgba, cut.width, cut.height, preview.width, preview.height);
      if (!mounted || job != _job) {
        image.dispose();
        return;
      }
      setState(() {
        _alpha = cut.alpha;
        _cutout = image;
        _head = head;
        _seg = _Seg.ready;
        _invalidateOutput();
      });
      if (!_userMoved) _autoFit(animate: _step == _Step.align);
    } on PlatformException catch (e) {
      debugPrint('Passport photo segmentation failed: ${e.code} ${e.message}');
      if (!mounted || job != _job) return;
      final text = '${e.code} ${e.message} ${e.details}'.toLowerCase();
      final downloading = ['download', 'waiting', 'unavailable', 'module'].any(text.contains);
      if (downloading && _autoRetries < _maxAutoRetries) {
        _autoRetries++;
        setState(() => _seg = _Seg.downloading);
        _retryTimer?.cancel();
        _retryTimer = Timer(_retryDelay, () {
          if (mounted && job == _job) _segment(job);
        });
      } else {
        setState(() => _seg = downloading ? _Seg.notReady : _Seg.failed);
      }
    } catch (e) {
      debugPrint('Passport photo segmentation failed: $e');
      if (mounted && job == _job) setState(() => _seg = _Seg.failed);
    }
  }

  void _retrySegment() {
    _autoRetries = 0;
    _segment(_job);
  }

  // ── Editing ─────────────────────────────────────────────────────────────

  void _autoFit({required bool animate}) {
    final preset = _preset, head = _head;
    if (preset == null || !_photoReady) return;
    final target = head == null
        ? EditTransform.identity
        : fitHead(spec: preset.spec, imageW: _srcW, imageH: _srcH, head: head);
    if (!animate) {
      _fitAnim.stop();
      _transform.value = target;
    } else {
      _animFrom = _transform.value;
      _animTo = target;
      _fitAnim.forward(from: 0);
    }
    _invalidateOutput();
  }

  void _onTransform(EditTransform t) {
    _fitAnim.stop();
    _userMoved = true;
    _transform.value = t;
    _invalidateOutput();
  }

  void _setRotation(double radians) {
    final preset = _preset;
    if (preset == null) return;
    final c = (x: 0.5, y: 0.5 / preset.spec.aspect);
    final cur = _transform.value;
    _onTransform(
      applyGesture(
        start: cur,
        aspect: preset.spec.aspect,
        focalStart: c,
        focalNow: c,
        rotationDelta: radians - cur.rotation,
      ),
    );
  }

  PhotoBg get _effectiveBg => _alpha != null ? _bg : PhotoBg.original;

  List<double>? get _tone => isNeutralTone(_brightness, _contrast) ? null : toneMatrix(_brightness, _contrast);

  // ── Output ──────────────────────────────────────────────────────────────

  void _invalidateOutput() {
    _photoKey = null;
    _photoFile = null;
  }

  int _currentKey() =>
      Object.hash(_preparedPath, _preset?.spec, _transform.value, _effectiveBg, _brightness, _contrast);

  Future<void> _renderPhoto() async {
    final preset = _preset, prepared = _preparedPath;
    if (preset == null || prepared == null) return;
    final key = _currentKey();
    if (_photoKey == key && _photoBytes != null) return;
    final job = _job;
    setState(() {
      _rendering = true;
      _renderFailed = false;
    });
    try {
      final outW = preset.spec.widthPx(), outH = preset.spec.heightPx();
      final bg = _effectiveBg;
      final bytes = await compute(
        renderPhotoInIsolate,
        RenderJob(
          sourcePath: prepared,
          sourceW: _srcW,
          sourceH: _srcH,
          map: outputToSource(
            t: _transform.value,
            imageW: _srcW,
            imageH: _srcH,
            aspect: preset.spec.aspect,
            outW: outW,
            outH: outH,
          ),
          outW: outW,
          outH: outH,
          alpha: bg == PhotoBg.original ? null : _alpha,
          bgArgb: bg.argb,
          brightness: _brightness,
          contrast: _contrast,
        ),
      );
      if (!mounted || job != _job) return;
      setState(() {
        _photoBytes = bytes;
        _photoImage = MemoryImage(bytes);
        _photoKey = key;
        _photoFile = null;
        _rendering = false;
      });
      HapticFeedback.lightImpact();
    } catch (e) {
      debugPrint('Passport photo render failed: $e');
      if (mounted && job == _job) {
        setState(() {
          _rendering = false;
          _renderFailed = true;
        });
      }
    }
  }

  String _baseName(String kind) {
    final tag = _preset?.fileTag ?? 'photo';
    return '${kind}_${tag}_${DateTime.now().millisecondsSinceEpoch}';
  }

  Future<File?> _photoAsFile() async {
    final cached = _photoFile;
    if (cached != null && await cached.exists()) return cached;
    final bytes = _photoBytes, dir = _workDir;
    if (bytes == null || dir == null) return null;
    final file = File(p.join(dir.path, '${_baseName('passport_photo')}.jpg'));
    await file.writeAsBytes(bytes, flush: true);
    return _photoFile = file;
  }

  SheetLayout? get _layout {
    final preset = _preset;
    if (preset == null) return null;
    return layoutSheet(_paper, preset.spec.widthMm, preset.spec.heightMm, count: _copies);
  }

  Future<void> _run(String action, Future<void> Function() body) async {
    if (_busy != null) return;
    setState(() => _busy = action);
    try {
      await body();
    } catch (e) {
      debugPrint('Passport photo $action failed: $e');
      if (mounted) _snack(AppLocalizations.of(context).commonSaveFailed);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _afterSave(bool ok, {bool downloads = false}) async {
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    _snack(ok ? (downloads ? l.commonSavedToDownloads : l.commonSavedToGallery) : l.commonSaveFailed);
    if (ok) await ref.read(adsServiceProvider).showInterstitialIfAllowed();
  }

  Future<void> _savePhoto() => _run('photo', () async {
    final bytes = _photoBytes;
    if (bytes == null) return;
    final ok = await FileUtils.saveImageToGallery(
      bytes: bytes,
      fileName: '${_baseName('passport_photo')}.jpg',
      toolId: _toolId,
    );
    await _afterSave(ok);
  });

  Future<void> _sharePhoto() => _run('sharePhoto', () async {
    final file = await _photoAsFile();
    if (file == null) return;
    await Share.shareXFiles([XFile(file.path, mimeType: 'image/jpeg')]);
  });

  Future<void> _compress() async {
    final file = await _photoAsFile();
    final tool = ToolRegistry.byId('compress_to_size');
    if (file == null || tool == null || !mounted) return;
    openTool(
      context,
      ref,
      tool,
      input: ToolInput(paths: [file.path], kind: InputKind.image),
    );
  }

  Future<File?> _sheetFile({required bool pdf}) async {
    final layout = _layout, photo = _photoBytes, dir = _workDir;
    if (layout == null || photo == null || dir == null || layout.count == 0) return null;
    final job = SheetJob(photo, layout);
    final bytes = await compute(pdf ? renderSheetPdfInIsolate : renderSheetJpgInIsolate, job);
    final file = File(p.join(dir.path, '${_baseName('passport_photos_${_paper.name}')}.${pdf ? 'pdf' : 'jpg'}'));
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> _saveSheetPdf() => _run('pdf', () async {
    final file = await _sheetFile(pdf: true);
    if (file == null) return;
    final outcome = await FileUtils.saveToDownloads(
      sourcePath: file.path,
      fileName: p.basenameWithoutExtension(file.path),
      ext: 'pdf',
      mimeType: 'application/pdf',
      toolId: _toolId,
    );
    if (!mounted) return;
    if (outcome == SaveOutcome.downloaded) {
      await _afterSave(true, downloads: true);
    } else {
      _snack(AppLocalizations.of(context).ppSharedInstead);
    }
  });

  Future<void> _saveSheetJpg() => _run('jpg', () async {
    final file = await _sheetFile(pdf: false);
    if (file == null) return;
    final ok = await FileUtils.saveImageToGallery(
      bytes: await file.readAsBytes(),
      fileName: p.basename(file.path),
      toolId: _toolId,
    );
    await _afterSave(ok);
  });

  Future<void> _shareSheet() => _run('shareSheet', () async {
    final file = await _sheetFile(pdf: true);
    if (file == null) return;
    await Share.shareXFiles([XFile(file.path, mimeType: 'application/pdf')]);
  });

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final labels = [l.ppStepSize, l.ppStepAlign, l.ppStepBackground, l.ppStepSave];
    return PopScope(
      canPop: _step == _Step.size,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: ToolScaffold(
        title: l.toolPassportPhotoTitle,
        accentColor: _accent,
        body: Column(
          children: [
            PassportStepHeader(
              labels: labels,
              current: _step.index,
              enabled: (i) => _canGo(_Step.values[i]),
              onTap: (i) => _goTo(_Step.values[i]),
              accent: _accent,
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                child: KeyedSubtree(
                  key: ValueKey(_step),
                  child: switch (_step) {
                    _Step.size => _buildSizeStep(l),
                    _Step.align => _buildAlignStep(l),
                    _Step.background => _buildBackgroundStep(l),
                    _Step.save => _buildSaveStep(l),
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Step 1 ─ size

  Widget _buildSizeStep(AppLocalizations l) {
    final theme = Theme.of(context);
    final q = _query.trim();
    bool matches(PhotoPreset p) => q.isEmpty || presetMatches(p, '${presetTitle(l, p)} ${presetSubtitle(l, p)}', q);
    final countries = photoPresets.where((p) => p.country != null && matches(p)).toList();
    final common = photoPresets.where((p) => p.country == null && matches(p)).toList();
    final last = _lastUsed;
    final ql = q.toLowerCase();
    final showCustom = q.isEmpty || l.ppCustomSize.toLowerCase().contains(ql) || 'custom'.contains(ql);

    Widget tile(PhotoPreset p) => Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 8),
      child: PresetTile(
        preset: p,
        title: presetTitle(l, p),
        subtitle: presetSubtitle(l, p),
        selected: _preset?.storageKey == p.storageKey,
        accent: _accent,
        onTap: () => _selectPreset(p),
      ),
    );

    Widget header(String text) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 16, 4, 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w800,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );

    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 24),
      children: [
        if (_load != _Load.none) ...[_photoCard(l), const SizedBox(height: 12)],
        Text(l.ppChooseSizeTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(
          l.ppChooseSizeBody,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: l.ppSearchHint,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: l.commonClear,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                  ),
            filled: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
          ),
        ),
        if (q.isEmpty && last != null) ...[header(l.ppLastUsed), tile(last)],
        if (countries.isNotEmpty) ...[header(l.ppCountries), ...countries.map(tile)],
        if (common.isNotEmpty || showCustom) header(l.ppCommonSizes),
        ...common.map(tile),
        if (showCustom)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 8),
            child: PresetTile(
              preset: _preset?.isCustom == true ? _preset! : PhotoPreset.custom(35, 45),
              title: l.ppCustomSize,
              subtitle: _preset?.isCustom == true ? _preset!.sizeLabel : l.ppCustomSizeDesc,
              selected: _preset?.isCustom == true,
              accent: _accent,
              leadingIcon: Icons.tune_rounded,
              onTap: () async {
                final custom = await showCustomSizeSheet(context, accent: _accent, initial: _preset);
                if (custom != null && mounted) _selectPreset(custom);
              },
            ),
          ),
        if (countries.isEmpty && common.isEmpty && !showCustom)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(vertical: 32),
            child: Text(
              l.ppNoResults,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        const OfficialRulesNote(),
      ],
    );
  }

  Widget _photoCard(AppLocalizations l) {
    final theme = Theme.of(context);
    final original = _original;
    return GlassCard(
      accentColor: _accent,
      padding: const EdgeInsetsDirectional.all(12),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 52,
              height: 64,
              child: original == null
                  ? Center(
                      child: _load == _Load.failed
                          ? Icon(Icons.broken_image_outlined, color: theme.colorScheme.error)
                          : const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
                    )
                  : RawImage(image: original, fit: BoxFit.cover),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(switch (_load) {
                  _Load.failed => l.ppOpenFailed,
                  _Load.preparing => l.ppPreparing,
                  _ => l.ppPhotoAdded,
                }, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 8),
                  ),
                  onPressed: _load == _Load.preparing ? null : () => _pick(ImageSource.gallery),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 20),
                  label: Text(l.ppChangePhoto),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Step 2 ─ align (or pick a photo first)

  Widget _buildAlignStep(AppLocalizations l) {
    return switch (_load) {
      _Load.none => _buildPicker(l),
      _Load.failed => _buildPicker(l, failed: true),
      _Load.preparing => _buildPreparing(l),
      _Load.ready => _buildEditor(l),
    };
  }

  Widget _buildPicker(AppLocalizations l, {bool failed = false}) {
    final theme = Theme.of(context);
    Widget tip(IconData icon, String text) => Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 20, color: _accent),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 20, 24),
      children: [
        Center(
          child: GradientIconBadge(
            icon: failed ? Icons.broken_image_outlined : Icons.portrait_rounded,
            gradient: LinearGradient(colors: [_accent, _accent.withValues(alpha: 0.7)]),
            size: 72,
            iconSize: 34,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          failed ? l.ppOpenFailed : l.ppAddPhotoTitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Text(
          l.ppAddPhotoBody,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        GlassCard(
          accentColor: _accent,
          child: Column(
            children: [
              tip(Icons.wallpaper_rounded, l.ppTipWall),
              tip(Icons.wb_sunny_outlined, l.ppTipLight),
              tip(Icons.face_retouching_natural_rounded, l.ppTipLook),
            ],
          ),
        ),
        const SizedBox(height: 20),
        PremiumButton(
          label: l.commonGallery,
          icon: Icons.photo_library_rounded,
          accent: _accent,
          onPressed: () => _pick(ImageSource.gallery),
        ),
        const SizedBox(height: 12),
        PremiumOutlineButton(
          label: l.commonCamera,
          icon: Icons.photo_camera_rounded,
          accent: _accent,
          onPressed: () => _pick(ImageSource.camera),
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            FeatureBadge(icon: Icons.lock_outline_rounded, label: l.ppOnDevice, accent: _accent),
            FeatureBadge(icon: Icons.print_rounded, label: l.ppPrintReady, accent: _accent),
          ],
        ),
      ],
    );
  }

  Widget _buildPreparing(AppLocalizations l) {
    return Center(
      child: Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(dimension: 40, child: CircularProgressIndicator(color: _accent)),
            const SizedBox(height: 16),
            Text(l.ppPreparing, style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    );
  }

  Widget _frameView({required bool editor, String? semanticLabel}) {
    final l = AppLocalizations.of(context);
    final bg = _effectiveBg;
    return PassportFrameView(
      spec: _preset!.spec,
      sourceW: _srcW,
      sourceH: _srcH,
      original: _original!,
      cutout: _cutout,
      bgArgb: bg.argb,
      tone: _tone,
      transform: _transform,
      showGuides: editor,
      showOutside: editor,
      interactive: editor,
      compareOriginal: _comparing,
      onChanged: _onTransform,
      onInteractionStart: _fitAnim.stop,
      guideTopLabel: editor ? l.ppGuideTop : null,
      guideChinLabel: editor ? l.ppGuideChin : null,
      semanticLabel: semanticLabel,
      accent: _accent,
    );
  }

  Widget _buildEditor(AppLocalizations l) {
    final theme = Theme.of(context);
    final segWorking = _seg == _Seg.running || _seg == _Seg.downloading;
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 4),
            child: Text(
              l.ppAlignHint,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(child: _frameView(editor: true, semanticLabel: l.ppEditorLabel)),
          // Controls keep their natural height but never take more than
          // half the screen (large text): beyond that they scroll.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.5),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<EditTransform>(
                    valueListenable: _transform,
                    builder: (context, t, _) {
                      final covered = coversFrame(t: t, imageW: _srcW, imageH: _srcH, aspect: _preset!.spec.aspect);
                      final deg = t.rotation * 180 / 3.141592653589793;
                      return Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 0),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AnimatedSize(
                              duration: const Duration(milliseconds: 180),
                              child: covered || _effectiveBg != PhotoBg.original
                                  ? const SizedBox(width: double.infinity)
                                  : Padding(
                                      padding: const EdgeInsetsDirectional.only(bottom: 4),
                                      child: Row(
                                        children: [
                                          Icon(Icons.warning_amber_rounded, size: 18, color: theme.colorScheme.error),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              l.ppNotCovered,
                                              style: theme.textTheme.bodySmall?.copyWith(
                                                color: theme.colorScheme.error,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                            Row(
                              children: [
                                const Icon(Icons.rotate_right_rounded, size: 20),
                                const SizedBox(width: 4),
                                Flexible(child: Text(l.ppStraighten, maxLines: 1, overflow: TextOverflow.ellipsis)),
                                Expanded(
                                  flex: 3,
                                  child: Slider(
                                    value: deg.clamp(-15.0, 15.0),
                                    min: -15,
                                    max: 15,
                                    divisions: 120,
                                    label: '${deg.toStringAsFixed(1)}°',
                                    semanticFormatterCallback: (v) => '${v.toStringAsFixed(1)}°',
                                    onChanged: (v) => _setRotation(v * 3.141592653589793 / 180),
                                  ),
                                ),
                                SizedBox(
                                  width: 48,
                                  child: Text(
                                    '${deg.toStringAsFixed(1)}°',
                                    textAlign: TextAlign.end,
                                    style: theme.textTheme.labelMedium?.copyWith(
                                      fontFeatures: const [ui.FontFeature.tabularFigures()],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                                onPressed: _head == null
                                    ? null
                                    : () {
                                        HapticFeedback.lightImpact();
                                        _userMoved = false;
                                        _autoFit(animate: true);
                                      },
                                icon: segWorking
                                    ? const SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.auto_fix_high_rounded),
                                label: Text(
                                  segWorking ? l.ppAutoFitting : l.ppAutoFit,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  _userMoved = false;
                                  _fitAnim.stop();
                                  _animFrom = _transform.value;
                                  _animTo = EditTransform.identity;
                                  _fitAnim.forward(from: 0);
                                  _invalidateOutput();
                                },
                                icon: const Icon(Icons.restart_alt_rounded),
                                label: Text(l.commonReset, maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        PremiumButton(
                          label: l.ppNext,
                          icon: Icons.arrow_forward_rounded,
                          accent: _accent,
                          onPressed: () => _goTo(_Step.background),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Step 3 ─ background & light

  Widget _buildBackgroundStep(AppLocalizations l) {
    final theme = Theme.of(context);
    final segOk = _alpha != null;
    final status = switch (_seg) {
      _Seg.running || _Seg.idle => (l.ppBgFinding, false, true),
      _Seg.downloading => (l.ppBgDownloading, false, true),
      _Seg.notReady => (l.ppBgNotReady, true, false),
      _Seg.noPerson => (l.ppBgNoPerson, false, false),
      _Seg.failed => (l.ppBgFailed, true, false),
      _Seg.ready => (l.ppBgHint, false, false),
    };
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(24, 4, 24, 4),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Center(child: _frameView(editor: false, semanticLabel: l.ppYourPhoto)),
                  ),
                  PositionedDirectional(
                    end: 0,
                    bottom: 0,
                    child: _CompareButton(
                      label: l.ppHoldToCompare,
                      onChanged: (v) {
                        if (mounted && _step == _Step.background) setState(() => _comparing = v);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.55),
            child: SingleChildScrollView(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Row(
                      children: [
                        if (status.$3) ...[
                          const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 8),
                        ] else
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 8),
                            child: Icon(
                              segOk ? Icons.info_outline_rounded : Icons.error_outline_rounded,
                              size: 18,
                              color: segOk ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.error,
                            ),
                          ),
                        Expanded(
                          child: Text(
                            status.$1,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (status.$2)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                        onPressed: _retrySegment,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(l.commonRetry),
                      ),
                    ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 70 + MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5).scale(16),
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final b in PhotoBg.values)
                          BgSwatch(
                            bg: b,
                            label: bgName(l, b),
                            selected: _effectiveBg == b,
                            enabled: b == PhotoBg.original || segOk,
                            accent: _accent,
                            onTap: () => setState(() {
                              _bg = b;
                              _invalidateOutput();
                            }),
                          ),
                      ],
                    ),
                  ),
                  _ToneSlider(
                    icon: Icons.brightness_6_rounded,
                    label: l.ppBrightness,
                    value: _brightness,
                    min: -0.25,
                    max: 0.25,
                    neutral: 0,
                    format: (v) => '${v >= 0 ? '+' : ''}${(v * 100).round()}',
                    onChanged: (v) => setState(() {
                      _brightness = v;
                      _invalidateOutput();
                    }),
                  ),
                  _ToneSlider(
                    icon: Icons.contrast_rounded,
                    label: l.ppContrast,
                    value: _contrast,
                    min: 0.75,
                    max: 1.25,
                    neutral: 1,
                    format: (v) => '${v >= 1 ? '+' : ''}${((v - 1) * 100).round()}',
                    onChanged: (v) => setState(() {
                      _contrast = v;
                      _invalidateOutput();
                    }),
                  ),
                  const SizedBox(height: 8),
                  PremiumButton(
                    label: l.ppNext,
                    icon: Icons.arrow_forward_rounded,
                    accent: _accent,
                    onPressed: () => _goTo(_Step.save),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Step 4 ─ save

  Widget _buildSaveStep(AppLocalizations l) {
    final theme = Theme.of(context);
    final stale = _photoBytes == null || _photoKey != _currentKey();
    if (_rendering || (stale && !_renderFailed)) {
      return Center(
        child: Semantics(
          liveRegion: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(dimension: 40, child: CircularProgressIndicator(color: _accent)),
              const SizedBox(height: 16),
              Text(l.ppRendering, style: theme.textTheme.titleMedium),
            ],
          ),
        ),
      );
    }
    if (_renderFailed || _photoImage == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsetsDirectional.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 56, color: theme.colorScheme.error),
              const SizedBox(height: 12),
              Text(l.ppRenderFailed, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 20),
              PremiumButton(
                label: l.commonRetry,
                icon: Icons.refresh_rounded,
                accent: _accent,
                expanded: false,
                onPressed: _renderPhoto,
              ),
            ],
          ),
        ),
      );
    }
    final preset = _preset!;
    final spec = preset.spec;
    final layout = _layout!;
    final busy = _busy != null;
    Widget spinnerOr(String action, IconData icon) => _busy == action
        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
        : Icon(icon);

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 24),
      children: [
        // ── Single photo ──
        GlassCard(
          accentColor: _accent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    image: true,
                    label: '${l.ppYourPhoto}, ${preset.sizeLabel}',
                    child: Container(
                      height: 150,
                      width: 150 * spec.aspect,
                      decoration: BoxDecoration(
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.18),
                            blurRadius: 12,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Image(image: _photoImage!, fit: BoxFit.fill, gaplessPlayback: true),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.ppYourPhoto, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 2),
                        Text(
                          '${presetTitle(l, preset)} · ${preset.sizeLabel}',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            InfoChip(
                              icon: Icons.aspect_ratio_rounded,
                              label: l.ppPixels(spec.widthPx(), spec.heightPx()),
                              accent: _accent,
                            ),
                            InfoChip(icon: Icons.print_rounded, label: l.ppDpi(exportDpi), accent: _accent),
                            InfoChip(icon: Icons.sd_card_outlined, label: sizeLabel(_photoBytes), accent: _accent),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              PremiumButton(
                label: l.ppSavePhoto,
                icon: Icons.save_alt_rounded,
                accent: _accent,
                onPressed: busy ? null : _savePhoto,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: busy ? null : _sharePhoto,
                      icon: spinnerOr('sharePhoto', Icons.share_rounded),
                      label: Text(l.commonShare, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: busy ? null : _compress,
                      icon: const Icon(Icons.compress_rounded),
                      label: Text(l.ppMakeSmaller, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l.ppMakeSmallerHint,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // ── Print sheet ──
        GlassCard(
          accentColor: _accent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.grid_view_rounded, color: _accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.ppPrintSheet,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                l.ppPrintSheetBody,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              SegmentedButton<SheetPaper>(
                segments: [
                  ButtonSegment(
                    value: SheetPaper.photo4x6,
                    label: Text(l.ppPaper4x6, textAlign: TextAlign.center),
                  ),
                  ButtonSegment(value: SheetPaper.a4, label: Text(l.ppPaperA4)),
                ],
                selected: {_paper},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() {
                  _paper = s.first;
                  _copies = null;
                }),
              ),
              const SizedBox(height: 16),
              if (layout.capacity > 0) SheetPreview(layout: layout, photo: _photoImage!),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        l.ppCopiesFit(layout.capacity),
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  if (layout.capacity > 1) ...[
                    IconButton(
                      tooltip: l.ppFewerCopies,
                      onPressed: layout.count > 1 ? () => setState(() => _copies = layout.count - 1) : null,
                      icon: const Icon(Icons.remove_circle_outline_rounded),
                    ),
                    Semantics(
                      label: l.ppCopies,
                      child: Text(
                        '${layout.count}',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: l.ppMoreCopies,
                      onPressed: layout.count < layout.capacity
                          ? () =>
                                setState(() => _copies = layout.count + 1 >= layout.capacity ? null : layout.count + 1)
                          : null,
                      icon: const Icon(Icons.add_circle_outline_rounded),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              PremiumButton(
                label: l.ppSavePdf,
                icon: _busy == 'pdf' ? Icons.hourglass_top_rounded : Icons.picture_as_pdf_rounded,
                accent: _accent,
                onPressed: busy || layout.count == 0 ? null : _saveSheetPdf,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: busy || layout.count == 0 ? null : _saveSheetJpg,
                      icon: spinnerOr('jpg', Icons.image_outlined),
                      label: Text(l.ppSaveImage, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                      onPressed: busy || layout.count == 0 ? null : _shareSheet,
                      icon: spinnerOr('shareSheet', Icons.share_rounded),
                      label: Text(l.commonShare, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.straighten_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.ppPrintTip,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const OfficialRulesNote(),
        const SizedBox(height: 8),
        Center(
          child: TextButton.icon(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: busy ? null : () => _pick(ImageSource.gallery),
            icon: const Icon(Icons.add_photo_alternate_outlined),
            label: Text(l.ppNewPhoto),
          ),
        ),
      ],
    );
  }
}

HeadEstimate? _estimateHeadJob((Uint8List, int, int) job) => estimateHead(job.$1, job.$2, job.$3);

/// Press and hold to see the original photo.
class _CompareButton extends StatelessWidget {
  const _CompareButton({required this.label, required this.onChanged});

  final String label;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: () {
        // Screen readers can't hold: toggle briefly instead.
        onChanged(true);
        Future.delayed(const Duration(seconds: 2), () => onChanged(false));
      },
      child: Listener(
        onPointerDown: (_) {
          HapticFeedback.selectionClick();
          onChanged(true);
        },
        onPointerUp: (_) => onChanged(false),
        onPointerCancel: (_) => onChanged(false),
        child: Tooltip(
          message: label,
          child: Container(
            width: 48,
            height: 48,
            margin: const EdgeInsetsDirectional.all(4),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), shape: BoxShape.circle),
            child: const Icon(Icons.compare_rounded, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _ToneSlider extends StatelessWidget {
  const _ToneSlider({
    required this.icon,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.neutral,
    required this.format,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final double value, min, max, neutral;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Flexible(
          flex: 2,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
        ),
        Expanded(
          flex: 5,
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: 50,
            label: format(value),
            semanticFormatterCallback: format,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 40,
          child: InkWell(
            onTap: value == neutral ? null : () => onChanged(neutral),
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 48,
              child: Center(
                child: Text(
                  format(value),
                  style: theme.textTheme.labelMedium?.copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
