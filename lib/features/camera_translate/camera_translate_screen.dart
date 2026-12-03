import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart' show openAppSettings;
import 'package:share_plus/share_plus.dart';
import 'package:utility_toolbox/core/services/ads_service.dart';
import 'package:utility_toolbox/core/services/permission_service.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/gradient_icon_badge.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_engine.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_overlay.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_widgets.dart';
import 'package:utility_toolbox/features/translation/providers/translation_providers.dart'
    show sourceLanguageProvider, targetLanguageProvider;
import 'package:utility_toolbox/features/translation/services/translation_voice_service.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Camera Translate: take or pick a photo, read its text on-device and
/// draw the translation right on the picture (Lens-style), on a still
/// photo so no live camera stream is needed.
class CameraTranslateScreen extends ConsumerStatefulWidget {
  const CameraTranslateScreen({super.key, this.initialPath});

  /// Photo shared to the app / opened with it: processed straight away.
  final String? initialPath;

  @override
  ConsumerState<CameraTranslateScreen> createState() => _CameraTranslateScreenState();
}

enum _Phase { start, preparing, reading, downloading, translating, finishing, ready, noText, error }

const _accent = Color(0xFF0089B8);
const _gradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xFF0089B8), Color(0xFF00B4D8)],
);
const _toolId = 'camera_translate';

class _CameraTranslateScreenState extends ConsumerState<CameraTranslateScreen> with TickerProviderStateMixin {
  final _engine = CameraTranslateEngine();
  late final TranslationVoiceService _voice;
  late final Set<String> _supported = CameraTranslateEngine.supportedCodes;
  late final Future<void> _prefsReady = _loadPrefs();

  late final AnimationController _scan = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late final AnimationController _zoomAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  final _viewer = TransformationController();
  Animation<Matrix4>? _zoomTween;
  Offset _doubleTapAt = Offset.zero;

  _Phase _phase = _Phase.start;
  CameraTranslateFailure? _failure;
  _Phase _failedAt = _Phase.reading;

  String _source = CameraTranslatePrefs.auto;
  String _target = 'en';

  /// Bumped for each run so results of a cancelled/replaced run are dropped.
  int _job = 0;
  bool _picking = false;

  Directory? _workDir;
  String? _pickedPath;
  PreparedPhoto? _photo;
  List<TextUnit> _units = const [];
  OcrScript? _readScript;
  List<OverlayItem> _items = const [];
  String? _detected;
  bool _allSame = false;

  int _done = 0, _total = 0;
  String? _downloadLang;
  int _downloadStep = 0, _downloadSteps = 0;

  bool _showOriginal = false;
  bool _peek = false;
  int? _selected;
  bool _busyExport = false;
  File? _exported;

  // ── Lifecycle ────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _voice = ref.read(translationVoiceServiceProvider);
    _zoomAnim.addListener(() {
      final t = _zoomTween;
      if (t != null) _viewer.value = t.value;
    });
    final path = widget.initialPath;
    if (path != null && path.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start(path);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Needs the app locale for the default target, so not in initState.
    unawaited(_prefsReady);
  }

  @override
  void dispose() {
    _job++;
    _scan.dispose();
    _zoomAnim.dispose();
    _viewer.dispose();
    _voice.stopSpeaking().ignore();
    _engine.dispose();
    _disposeItems();
    _photo?.dispose();
    final dir = _workDir;
    if (dir != null) dir.delete(recursive: true).ignore();
    super.dispose();
  }

  String get _appLanguage => Localizations.localeOf(context).languageCode;

  Future<void> _loadPrefs() async {
    final saved = await CameraTranslatePrefs.load();
    if (!mounted) return;
    final appLang = _appLanguage;
    var source = saved.source ?? CameraTranslatePrefs.auto;
    if (source != CameraTranslatePrefs.auto && !canReadFromPhoto(source)) source = CameraTranslatePrefs.auto;
    var target = saved.target ?? defaultTarget(appLang, _supported);
    if (!_supported.contains(target)) target = defaultTarget(appLang, _supported);
    if (source == target) source = CameraTranslatePrefs.auto;
    setState(() {
      _source = source;
      _target = target;
    });
  }

  void _savePrefs() => CameraTranslatePrefs.save(source: _source, target: _target).ignore();

  void _disposeItems() {
    for (final i in _items) {
      i.dispose();
    }
    _items = const [];
    _exported = null;
  }

  bool _isWorking(_Phase phase) => switch (phase) {
    _Phase.preparing || _Phase.reading || _Phase.downloading || _Phase.translating || _Phase.finishing => true,
    _ => false,
  };

  void _setPhase(_Phase phase) {
    if (_isWorking(phase)) {
      if (!_scan.isAnimating) _scan.repeat();
    } else {
      _scan.stop();
    }
    setState(() => _phase = phase);
  }

  // ── Picking ──────────────────────────────────────────────────────────────

  Future<void> _pick(ImageSource source) async {
    if (_picking) return;
    _picking = true;
    try {
      if (source == ImageSource.camera) {
        final outcome = await ref.read(permissionServiceProvider).requestCamera();
        if (!mounted) return;
        if (outcome != PermissionOutcome.granted) {
          final l = AppLocalizations.of(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(l.commonPermissionNeeded),
              action: outcome == PermissionOutcome.permanentlyDenied
                  ? SnackBarAction(label: l.commonOpenSettings, onPressed: openAppSettings)
                  : null,
            ),
          );
          return;
        }
      }
      final picked = await ImagePicker().pickImage(source: source, requestFullMetadata: false);
      if (picked == null || !mounted) return;
      await _start(picked.path);
    } catch (e) {
      debugPrint('Camera translate: pick failed: $e');
    } finally {
      _picking = false;
    }
  }

  // ── Pipeline ─────────────────────────────────────────────────────────────

  Future<void> _start(String path) async {
    final job = ++_job;
    await _prefsReady;
    if (!mounted || job != _job) return;
    _resetResult();
    _pickedPath = path;
    _photo?.dispose();
    _photo = null;
    _setPhase(_Phase.preparing);
    await _guard(job, () async {
      final old = _workDir;
      if (old != null) old.delete(recursive: true).ignore();
      final dir = _workDir = await Directory.systemTemp.createTemp('camera_translate_');
      final photo = await _engine.prepare(path, dir);
      if (!mounted || job != _job) {
        photo.dispose();
        return;
      }
      setState(() => _photo = photo);
      await _read(job);
    });
  }

  void _resetResult() {
    _disposeItems();
    _units = const [];
    _readScript = null;
    _detected = null;
    _allSame = false;
    _selected = null;
    _showOriginal = false;
    _peek = false;
    _failure = null;
    _viewer.value = Matrix4.identity();
  }

  Future<void> _read(int job) async {
    final photo = _photo;
    if (photo == null) return;
    _setPhase(_Phase.reading);
    final script = _source == CameraTranslatePrefs.auto ? null : ocrScriptFor(_source);
    final page = await _engine.recognize(
      photo.path,
      script: script,
      autoOrder: autoScriptOrder(_appLanguage),
    );
    if (!mounted || job != _job) return;
    final units = buildUnits(page.blocks);
    _units = units;
    _readScript = page.script;
    if (!units.any((u) => needsTranslation(u.text))) {
      HapticFeedback.mediumImpact();
      _setPhase(_Phase.noText);
      return;
    }
    await _translate(job);
  }

  Future<void> _translate(int job) async {
    final photo = _photo;
    if (photo == null || _units.isEmpty) return;
    final units = _units;
    final target = _target;
    final langs = _source == CameraTranslatePrefs.auto
        ? assignLanguages(
            [for (final u in units) (text: u.text, detected: u.language)],
            supported: _supported,
          )
        : List<String>.filled(units.length, _source);
    _detected = mainLanguage(langs, [for (final u in units) u.text]);

    final todo = <int>[
      for (var i = 0; i < units.length; i++)
        if (langs[i] != target && needsTranslation(units[i].text)) i,
    ];
    _allSame = todo.isEmpty && units.any((u) => needsTranslation(u.text));

    // First-time language downloads (≈ 30 MB each).
    final needed = <String>{for (final i in todo) langs[i], if (todo.isNotEmpty) target};
    final missing = <String>[];
    for (final code in needed) {
      if (!await _engine.isModelReady(code)) missing.add(code);
    }
    if (!mounted || job != _job) return;
    for (var k = 0; k < missing.length; k++) {
      setState(() {
        _downloadLang = missing[k];
        _downloadStep = k + 1;
        _downloadSteps = missing.length;
      });
      _setPhase(_Phase.downloading);
      await _engine.download(missing[k]);
      if (!mounted || job != _job) return;
    }

    // Translate each distinct text once.
    final cache = <String, String>{};
    final keys = {for (final i in todo) '${langs[i]}\u0000${units[i].text}'};
    setState(() {
      _done = 0;
      _total = keys.length;
    });
    _setPhase(_Phase.translating);
    for (final key in keys) {
      final split = key.indexOf('\u0000');
      final from = key.substring(0, split);
      final text = key.substring(split + 1);
      cache[key] = (await _engine.translate(text, from, target)).trim();
      if (!mounted || job != _job) return;
      setState(() => _done++);
    }

    _setPhase(_Phase.finishing);
    final translated = [
      for (var i = 0; i < units.length; i++)
        TranslatedUnit(
          unit: units[i],
          language: langs[i],
          translation: cache['${langs[i]}\u0000${units[i].text}'] ?? units[i].text,
        ),
    ];
    final items = await layoutOverlay(
      units: translated,
      rgba: photo.rgba,
      width: photo.width,
      height: photo.height,
      direction: directionFor(target),
      cancelled: () => !mounted || job != _job,
    );
    if (!mounted || job != _job) {
      for (final i in items) {
        i.dispose();
      }
      return;
    }
    _disposeItems();
    _items = items;
    _selected = null;
    HapticFeedback.lightImpact();
    _setPhase(_Phase.ready);
  }

  /// Runs a pipeline step; maps failures to the error screen.
  Future<void> _guard(int job, Future<void> Function() body) async {
    try {
      await body();
    } on CameraTranslateException catch (e) {
      if (mounted && job == _job) _fail(e.failure);
    } catch (e) {
      debugPrint('Camera translate failed: $e');
      if (mounted && job == _job) {
        _fail(_phase == _Phase.preparing ? CameraTranslateFailure.openFailed : CameraTranslateFailure.translateFailed);
      }
    }
  }

  void _fail(CameraTranslateFailure failure) {
    HapticFeedback.mediumImpact();
    _failure = failure;
    _failedAt = _phase;
    _setPhase(_Phase.error);
  }

  void _cancel() {
    _job++;
    _resetResult();
    _photo?.dispose();
    _photo = null;
    _setPhase(_Phase.start);
  }

  /// Retry after an error or "no text": re-runs from the failed stage on
  /// the same photo (or re-opens the photo if it never loaded).
  void _retry() {
    final job = ++_job;
    if (_photo == null) {
      final path = _pickedPath;
      if (path != null) _start(path);
      return;
    }
    final translateOnly = _failure == CameraTranslateFailure.downloadFailed ||
        (_failure == CameraTranslateFailure.translateFailed && _failedAt != _Phase.reading && _units.isNotEmpty);
    _failure = null;
    _guard(job, () => translateOnly ? _translate(job) : _read(job));
  }

  // ── Languages ────────────────────────────────────────────────────────────

  List<String> get _readableCodes => _supported.where(canReadFromPhoto).toList();

  String _fallbackTarget(String exclude) {
    for (final c in [_appLanguage, 'en', 'es']) {
      if (c != exclude && _supported.contains(c)) return c;
    }
    return 'en';
  }

  Future<void> _pickSource() async {
    final l = AppLocalizations.of(context);
    final code = await showLanguagePicker(
      context: context,
      title: l.cameraTranslateFrom,
      selected: _source,
      codes: _readableCodes,
      accent: _accent,
      includeAuto: true,
      note: l.cameraTranslateScriptsNote,
    );
    if (code == null || !mounted || code == _source) return;
    final oldSource = _source;
    final oldScript = _readScript;
    setState(() {
      if (code == _target) {
        _target = oldSource != CameraTranslatePrefs.auto ? oldSource : _fallbackTarget(code);
      }
      _source = code;
    });
    _savePrefs();
    // Re-read only when the text has to be read with another script.
    final newScript = code == CameraTranslatePrefs.auto ? null : ocrScriptFor(code);
    _rerun(reRead: newScript == null || newScript != oldScript || _units.isEmpty);
  }

  Future<void> _pickTarget() async {
    final l = AppLocalizations.of(context);
    final code = await showLanguagePicker(
      context: context,
      title: l.cameraTranslateTo,
      selected: _target,
      codes: _supported.toList(),
      accent: _accent,
    );
    if (code == null || !mounted || code == _target) return;
    var reRead = false;
    setState(() {
      if (code == _source) {
        final old = _target;
        _source = canReadFromPhoto(old) ? old : CameraTranslatePrefs.auto;
        reRead = true;
      }
      _target = code;
    });
    _savePrefs();
    _rerun(reRead: reRead);
  }

  void _swap() {
    if (_source == CameraTranslatePrefs.auto || !canReadFromPhoto(_target)) return;
    HapticFeedback.selectionClick();
    setState(() {
      final s = _source;
      _source = _target;
      _target = s;
    });
    _savePrefs();
    _rerun(reRead: true);
  }

  /// After a language change on a photo that is already loaded.
  void _rerun({required bool reRead}) {
    if (_photo == null || _phase == _Phase.start || _isWorking(_phase)) return;
    final job = ++_job;
    // "No text" may have been a wrong script: always read again then.
    final read = reRead || _units.isEmpty || _phase == _Phase.noText;
    _selected = null;
    _failure = null;
    _guard(job, () => read ? _read(job) : _translate(job));
  }

  // ── Result actions ───────────────────────────────────────────────────────

  String get _translatedText =>
      _items.map((i) => i.data.translation.trim()).where((t) => t.isNotEmpty).join('\n');

  String get _sourceText => _items.map((i) => i.data.unit.text.trim()).where((t) => t.isNotEmpty).join('\n');

  void _copyAll() {
    final text = _translatedText;
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).commonCopied)));
  }

  void _openTranslator() {
    final tool = ToolRegistry.byId('translation');
    final text = _sourceText;
    if (tool == null || text.isEmpty) return;
    final from = CameraTranslateEngine.languageFor(_detected ?? _source);
    final to = CameraTranslateEngine.languageFor(_target);
    if (from != null && to != null && from != to) {
      ref.read(sourceLanguageProvider.notifier).state = from;
      ref.read(targetLanguageProvider.notifier).state = to;
    }
    openTool(context, ref, tool, input: ToolInput(text: text, kind: InputKind.text));
  }

  Future<File?> _export() async {
    final cached = _exported;
    if (cached != null && await cached.exists()) return cached;
    final photo = _photo, dir = _workDir;
    if (photo == null || dir == null) return null;
    final items = _items;
    final png = await renderCompositePng(photo.image, items);
    var bytes = png;
    var ext = 'png';
    try {
      // JPEG is several times smaller for photos — friendlier for WhatsApp.
      final jpg = await FlutterImageCompress.compressWithList(png, quality: 90, format: CompressFormat.jpeg);
      if (jpg.isNotEmpty) {
        bytes = jpg;
        ext = 'jpg';
      }
    } catch (e) {
      debugPrint('Camera translate: JPEG encode failed, keeping PNG: $e');
    }
    final file = File(p.join(dir.path, 'translated_${DateTime.now().millisecondsSinceEpoch}.$ext'));
    await file.writeAsBytes(bytes, flush: true);
    if (identical(items, _items)) _exported = file;
    return file;
  }

  Future<void> _share() async {
    if (_busyExport) return;
    setState(() => _busyExport = true);
    File? file;
    try {
      file = await _export();
    } catch (e) {
      debugPrint('Camera translate: export failed: $e');
    }
    if (!mounted) return;
    setState(() => _busyExport = false);
    if (file == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).commonSaveFailed)));
      return;
    }
    final mime = file.path.endsWith('.png') ? 'image/png' : 'image/jpeg';
    await Share.shareXFiles([XFile(file.path, mimeType: mime)], text: _translatedText);
  }

  Future<void> _save() async {
    if (_busyExport) return;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busyExport = true);
    var ok = false;
    try {
      final file = await _export();
      if (file != null) {
        ok = await FileUtils.saveImageToGallery(
          bytes: await file.readAsBytes(),
          fileName: p.basename(file.path),
          mimeType: file.path.endsWith('.png') ? 'image/png' : 'image/jpeg',
          toolId: _toolId,
        );
      }
    } catch (e) {
      debugPrint('Camera translate: save failed: $e');
    }
    if (!mounted) return;
    setState(() => _busyExport = false);
    HapticFeedback.lightImpact();
    messenger.showSnackBar(SnackBar(content: Text(ok ? l.commonSavedToGallery : l.commonSaveFailed)));
    if (ok) await ref.read(adsServiceProvider).showInterstitialIfAllowed();
  }

  // ── Viewer interaction ───────────────────────────────────────────────────

  void _tapAt(Offset imagePoint, double scale) {
    final zoom = _viewer.value.getMaxScaleOnAxis();
    final slop = 8 / (scale * zoom);
    int? hit;
    var hitArea = double.infinity;
    for (var i = 0; i < _items.length; i++) {
      final box = _items[i].box;
      if (box.contains(imagePoint, slop: slop)) {
        final area = box.width * box.height;
        if (area < hitArea) {
          hit = i;
          hitArea = area;
        }
      }
    }
    if (hit != null) _openItem(hit);
  }

  Future<void> _openItem(int i) async {
    if (i < 0 || i >= _items.length) return;
    HapticFeedback.selectionClick();
    setState(() => _selected = i);
    final item = _items[i];
    await showTextDetailSheet(
      context: context,
      source: item.data.unit.text,
      sourceLanguage: item.data.language,
      translation: item.data.translation,
      targetLanguage: _target,
      translated: item.drawn,
      accent: _accent,
      gradient: _gradient,
    );
    if (mounted) setState(() => _selected = null);
  }

  void _onDoubleTap() {
    final current = _viewer.value;
    final Matrix4 end;
    if (current.getMaxScaleOnAxis() > 1.01) {
      end = Matrix4.identity();
    } else {
      const s = 2.5;
      final pt = _doubleTapAt;
      end = Matrix4.translationValues(-pt.dx * (s - 1), -pt.dy * (s - 1), 0)
        ..multiply(Matrix4.diagonal3Values(s, s, 1));
    }
    _zoomTween = Matrix4Tween(begin: current, end: end)
        .animate(CurvedAnimation(parent: _zoomAnim, curve: Curves.easeOutCubic));
    _zoomAnim.forward(from: 0);
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final showNew = _phase == _Phase.ready || _phase == _Phase.noText || _phase == _Phase.error;
    return ToolScaffold(
      title: l.toolCameraTranslateTitle,
      accentColor: _accent,
      actions: [
        if (showNew)
          IconButton(
            tooltip: l.cameraTranslateNewPhoto,
            onPressed: _busyExport ? null : _cancel,
            icon: const Icon(Icons.add_a_photo_outlined),
          ),
      ],
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: KeyedSubtree(
          key: ValueKey(switch (_phase) {
            _Phase.start => 0,
            _Phase.ready => 2,
            _Phase.noText || _Phase.error => 3,
            _ => 1,
          }),
          child: switch (_phase) {
            _Phase.start => _buildStart(l),
            _Phase.ready => _buildResult(l),
            _Phase.noText || _Phase.error => _buildProblem(l),
            _ => _buildWorking(l),
          },
        ),
      ),
    );
  }

  Widget _languageCard(AppLocalizations l, {bool compact = false}) {
    final canSwap = _source != CameraTranslatePrefs.auto && canReadFromPhoto(_target);
    final sourceValue = _source == CameraTranslatePrefs.auto && _detected != null && _phase == _Phase.ready
        ? l.cameraTranslateDetected(l.translateLanguageName(_detected!))
        : languageLabel(l, _source);
    return GlassCard(
      accentColor: _accent,
      padding: EdgeInsetsDirectional.all(compact ? 8 : 12),
      borderRadius: compact ? 20 : 24,
      child: Row(
        children: [
          Expanded(
            child: LanguageField(
              caption: l.cameraTranslateFrom,
              value: sourceValue,
              icon: _source == CameraTranslatePrefs.auto ? Icons.auto_awesome_rounded : null,
              accent: _accent,
              onTap: _isWorking(_phase) ? null : _pickSource,
            ),
          ),
          SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              tooltip: l.cameraTranslateSwap,
              onPressed: canSwap && !_isWorking(_phase) ? _swap : null,
              icon: Icon(Icons.swap_horiz_rounded, color: canSwap ? _accent : null),
            ),
          ),
          Expanded(
            child: LanguageField(
              caption: l.cameraTranslateTo,
              value: languageLabel(l, _target),
              accent: _accent,
              onTap: _isWorking(_phase) ? null : _pickTarget,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStart(AppLocalizations l) {
    final theme = Theme.of(context);
    final tips = [
      (Icons.center_focus_strong_rounded, l.cameraTranslateTipSteady),
      (Icons.wb_sunny_outlined, l.cameraTranslateTipLight),
      (Icons.touch_app_outlined, l.cameraTranslateTipTap),
      (Icons.translate_rounded, l.cameraTranslateScriptsNote),
    ];
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
      children: [
        GlassCard(
          accentColor: _accent,
          padding: const EdgeInsetsDirectional.fromSTEB(20, 24, 20, 20),
          borderRadius: 26,
          child: Column(
            children: [
              const GradientIconBadge(icon: Icons.g_translate_rounded, gradient: _gradient, size: 64, iconSize: 30),
              const SizedBox(height: 16),
              Text(
                l.cameraTranslateHeroTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.3),
              ),
              const SizedBox(height: 8),
              Text(
                l.cameraTranslateHeroBody,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.45),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  _Badge(icon: Icons.memory_rounded, label: l.translateBadgeOnDevice),
                  _Badge(icon: Icons.wifi_off_rounded, label: l.translateBadgeOffline),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _languageCard(l),
        const SizedBox(height: 18),
        PremiumButton(
          label: l.cameraTranslateTakePhoto,
          icon: Icons.photo_camera_rounded,
          gradient: _gradient,
          onPressed: () => _pick(ImageSource.camera),
        ),
        const SizedBox(height: 12),
        PremiumOutlineButton(
          label: l.cameraTranslateChoosePhoto,
          icon: Icons.photo_library_rounded,
          accent: _accent,
          onPressed: () => _pick(ImageSource.gallery),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
          child: Text(
            l.cameraTranslateTipsTitle,
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        FrostPanel(
          accentColor: _accent,
          padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 14, 6),
          child: Column(
            children: [
              for (final (icon, text) in tips)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: _accent.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, size: 18, color: _accent),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.35)),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildWorking(AppLocalizations l) {
    final theme = Theme.of(context);
    final photo = _photo;
    final (title, detail) = switch (_phase) {
      _Phase.preparing => (l.cameraTranslatePreparing, null),
      _Phase.reading => (l.cameraTranslateReading, null),
      _Phase.downloading => (
          l.cameraTranslateDownloading(l.translateLanguageName(_downloadLang ?? _target)),
          _downloadSteps > 1
              ? '${l.cameraTranslateDownloadStep(_downloadStep, _downloadSteps)} · ${l.cameraTranslateDownloadNote}'
              : l.cameraTranslateDownloadNote,
        ),
      _Phase.translating => (
          l.cameraTranslateTranslating,
          _total > 1 ? l.cameraTranslateProgress(_done, _total) : null,
        ),
      _ => (l.cameraTranslateFinishing, null),
    };
    final double? progress = switch (_phase) {
      _Phase.translating when _total > 0 => _done / _total,
      _ => null,
    };

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 16),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: photo == null
                  ? const SizedBox.shrink()
                  : AspectRatio(
                      aspectRatio: photo.width / photo.height,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RawImage(image: photo.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                            ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
                            if (!MediaQuery.disableAnimationsOf(context))
                              AnimatedBuilder(
                                animation: _scan,
                                builder: (context, _) => CustomPaint(painter: _ScanPainter(_scan.value)),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 16),
          GlassCard(
            accentColor: _accent,
            padding: const EdgeInsetsDirectional.fromSTEB(18, 16, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      if (_phase == _Phase.downloading)
                        const Icon(Icons.cloud_download_rounded, color: _accent)
                      else
                        const SizedBox.square(
                          dimension: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.6, color: _accent),
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    detail,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4),
                  ),
                ],
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: _accent,
                    backgroundColor: _accent.withValues(alpha: 0.15),
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    onPressed: _cancel,
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    icon: const Icon(Icons.close_rounded),
                    label: Text(l.commonCancel),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProblem(AppLocalizations l) {
    final theme = Theme.of(context);
    final noText = _phase == _Phase.noText;
    final (icon, title, body) = noText
        ? (
            Icons.text_fields_rounded,
            l.cameraTranslateNoTextTitle,
            '${l.cameraTranslateNoTextBody}\n${l.cameraTranslateNoTextHint}',
          )
        : switch (_failure) {
            CameraTranslateFailure.openFailed => (Icons.broken_image_outlined, null, l.cameraTranslateOpenFailed),
            CameraTranslateFailure.downloadFailed => (Icons.wifi_off_rounded, null, l.cameraTranslateDownloadFailed),
            CameraTranslateFailure.readerNotReady => (
                Icons.cloud_download_outlined,
                null,
                l.cameraTranslateReaderNotReady,
              ),
            CameraTranslateFailure.readTimeout => (Icons.hourglass_bottom_rounded, null, l.cameraTranslateReadTimeout),
            _ => (Icons.error_outline_rounded, null, l.cameraTranslateFailed),
          };
    final canRetry = _photo != null || (_pickedPath != null && _failure != CameraTranslateFailure.openFailed);
    final photo = _photo;

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
      children: [
        if (photo != null)
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: AspectRatio(
                aspectRatio: photo.width / photo.height,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Opacity(
                    opacity: 0.85,
                    child: RawImage(image: photo.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 18),
        Semantics(
          liveRegion: true,
          child: Column(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: (noText ? _accent : theme.colorScheme.error).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(icon, size: 32, color: noText ? _accent : theme.colorScheme.error),
              ),
              const SizedBox(height: 14),
              if (title != null) ...[
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.5),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (_failure != CameraTranslateFailure.openFailed) ...[
          _languageCard(l, compact: true),
          const SizedBox(height: 16),
        ],
        if (canRetry) ...[
          PremiumButton(
            label: l.cameraTranslateTryAgain,
            icon: Icons.refresh_rounded,
            gradient: _gradient,
            onPressed: _retry,
          ),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            Expanded(
              child: PremiumOutlineButton(
                label: l.cameraTranslateTakePhoto,
                icon: Icons.photo_camera_rounded,
                accent: _accent,
                dense: true,
                onPressed: () => _pick(ImageSource.camera),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: PremiumOutlineButton(
                label: l.cameraTranslateChoosePhoto,
                icon: Icons.photo_library_rounded,
                accent: _accent,
                dense: true,
                onPressed: () => _pick(ImageSource.gallery),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildResult(AppLocalizations l) {
    final theme = Theme.of(context);
    final photo = _photo!;
    final showTranslation = !_showOriginal && !_peek;
    final anyDrawn = _items.any((i) => i.drawn);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 8),
          child: _languageCard(l, compact: true),
        ),
        if (_allSame)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded, size: 18, color: _accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l.cameraTranslateAllSame(l.translateLanguageName(_target)),
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
                  ),
                ),
              ],
            ),
          )
        else if (anyDrawn)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  selectedBackgroundColor: _accent.withValues(alpha: 0.16),
                  selectedForegroundColor: _accent,
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                segments: [
                  ButtonSegment(
                    value: true,
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: Text(l.cameraTranslateOriginal, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.g_translate_rounded, size: 18),
                    label: Text(l.cameraTranslateTranslated, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ],
                selected: {_showOriginal},
                onSelectionChanged: (s) {
                  HapticFeedback.selectionClick();
                  setState(() => _showOriginal = s.first);
                },
              ),
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 12),
            child: LayoutBuilder(
              builder: (context, c) {
                final fitted = applyBoxFit(
                  BoxFit.contain,
                  Size(photo.width.toDouble(), photo.height.toDouble()),
                  c.biggest,
                ).destination;
                final scale = fitted.width / photo.width;
                return Semantics(
                  label: l.cameraTranslatePhotoLabel,
                  child: GestureDetector(
                    onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
                    onDoubleTap: _onDoubleTap,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: InteractiveViewer(
                        transformationController: _viewer,
                        minScale: 1,
                        maxScale: 6,
                        child: SizedBox(
                          width: c.maxWidth,
                          height: c.maxHeight,
                          child: Center(
                            child: GestureDetector(
                              onTapUp: (d) => _tapAt(d.localPosition / scale, scale),
                              onLongPressStart: (_) {
                                if (!anyDrawn) return;
                                HapticFeedback.selectionClick();
                                setState(() => _peek = true);
                              },
                              onLongPressEnd: (_) => setState(() => _peek = false),
                              onLongPressCancel: () => setState(() => _peek = false),
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  size: fitted,
                                  painter: TranslatedPhotoPainter(
                                    image: photo.image,
                                    items: _items,
                                    showTranslation: showTranslation,
                                    selected: _selected,
                                    highlight: _accent,
                                    onItemTap: _openItem,
                                    textDirection: directionFor(_target),
                                    sourceDirection: directionFor(_detected ?? _source),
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
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 0),
          child: Text(
            l.cameraTranslateHint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 8, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ResultAction(
                  icon: Icons.copy_all_rounded,
                  label: l.cameraTranslateCopyAll,
                  accent: _accent,
                  onTap: _items.isEmpty ? null : _copyAll,
                ),
              ),
              Expanded(
                child: ResultAction(
                  icon: Icons.translate_rounded,
                  label: l.cameraTranslateTranslatorShort,
                  semanticLabel: l.cameraTranslateOpenTranslator,
                  accent: _accent,
                  onTap: _items.isEmpty ? null : _openTranslator,
                ),
              ),
              Expanded(
                child: ResultAction(
                  icon: Icons.share_rounded,
                  label: l.commonShare,
                  accent: _accent,
                  busy: _busyExport,
                  onTap: _busyExport ? null : _share,
                ),
              ),
              Expanded(
                child: ResultAction(
                  icon: Icons.save_alt_rounded,
                  label: l.commonSave,
                  semanticLabel: l.cameraTranslateSaveToGallery,
                  accent: _accent,
                  onTap: _busyExport ? null : _save,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Feature pill like the shared FeatureBadge, but its label wraps instead
/// of overflowing at large font sizes.
class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: _accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: _accent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(color: _accent, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lens-style scanning sweep drawn over the photo while working.
class _ScanPainter extends CustomPainter {
  const _ScanPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height * Curves.easeInOutSine.transform(t < 0.5 ? t * 2 : 2 - t * 2);
    const band = 90.0;
    final rect = Rect.fromLTWH(0, y - band, size.width, band);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [const Color(0x0000E5FF), const Color(0xFF38E8FF).withValues(alpha: 0.35)],
        ).createShader(rect),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, y - 1.5, size.width, 3),
      Paint()..color = const Color(0xFF7DF3FF),
    );
  }

  @override
  bool shouldRepaint(_ScanPainter oldDelegate) => oldDelegate.t != t;
}
