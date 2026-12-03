import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:utility_toolbox/core/services/ads_service.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_images.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scanner_launcher.dart';
import 'package:utility_toolbox/features/doc_scanner/widgets/scan_widgets.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';
import 'package:utility_toolbox/features/id_card_scan/services/id_card_pdf.dart';
import 'package:utility_toolbox/features/id_card_scan/services/id_card_render.dart';
import 'package:utility_toolbox/features/id_card_scan/widgets/id_card_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

const _accent = Color(0xFF3D9BFF);

/// ID Card Scanner: guided front → back capture with Google's document
/// scanner (auto crop and straighten), then both sides on one page at real
/// ID-1 size (85.6 × 54 mm) — PDF for printing, or one stacked JPG for
/// WhatsApp. Works for CNIC, Aadhaar, driving licences, student cards.
class IdCardScanScreen extends ConsumerStatefulWidget {
  const IdCardScanScreen({super.key, @visibleForTesting this.debugSidePaths});

  /// Tests only: start with these sides already captured (front, back).
  final List<String>? debugSidePaths;

  @override
  ConsumerState<IdCardScanScreen> createState() => _IdCardScanScreenState();
}

enum _Busy { none, scanning, preparing, saving }

Future<String> _buildPdfInBackground(IdCardPdfJob job) => buildIdCardPdf(job);

class _IdCardScanScreenState extends ConsumerState<IdCardScanScreen> {
  Directory? _dir;
  ScanPage? _front;
  ScanPage? _back;
  int _nextId = 0;

  /// Upright pixel size of each capture (before rotation), by page id.
  final Map<int, ({int width, int height})> _sizes = {};
  final Map<String, Future<PreparedImage>> _prepared = {};

  _Busy _busy = _Busy.none;
  CardSide? _scanningSide;
  String Function(AppLocalizations l)? _error;
  bool _scannerFailed = false;

  CardPaper _paper = CardPaper.a4;
  CardSizeMode _mode = CardSizeMode.actual;
  bool _labels = true;

  final _name = TextEditingController();
  String _defaultName = '';
  bool _dirty = false;

  ({String signature, String path})? _pdf;
  ({String signature, String path})? _jpg;

  bool get _isBusy => _busy != _Busy.none;

  @override
  void initState() {
    super.initState();
    final debugSides = widget.debugSidePaths;
    if (debugSides != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        for (final (i, path) in debugSides.take(2).indexed) {
          final page = ScanPage(_nextId++, path);
          _sizes[page.id] = (width: 856, height: 540);
          _setSide(i == 0 ? CardSide.front : CardSide.back, page);
        }
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    final dir = _dir;
    if (dir != null) dir.delete(recursive: true).ignore();
    super.dispose();
  }

  Future<Directory> _workDir() async => _dir ??= await Directory.systemTemp.createTemp('id_card_');

  // ── Capture ─────────────────────────────────────────────────────────────

  Future<void> _capture(CardSide side) async {
    if (_isBusy) return;
    setState(() {
      _busy = _Busy.scanning;
      _scanningSide = side;
      _error = null;
    });
    List<String>? paths;
    try {
      ScannerLauncher.checkSupported();
      final dir = await _workDir();
      paths = await ScannerLauncher.scan(into: Directory(p.join(dir.path, 'sides')), pageLimit: 1);
    } on ScanLaunchException catch (e) {
      if (mounted) {
        setState(() {
          _scannerFailed = true;
          _error = switch (e.failure) {
            ScanFailure.androidOnly => (l) => l.docScanAndroidOnly,
            ScanFailure.playServices => (l) => l.docScanNeedsPlayServices(e.details),
            ScanFailure.failed => (l) => l.docScanStartFailed,
          };
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = _Busy.none;
          _scanningSide = null;
        });
      }
    }
    if (paths == null || paths.isEmpty || !mounted) return;
    await _adopt(side, paths.first);
  }

  /// Fallback when the scanner can't run: a plain photo, upright and sized.
  Future<void> _pickPhoto(CardSide side) async {
    if (_isBusy) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: ImageSource.gallery, requestFullMetadata: false);
    } on PlatformException catch (e) {
      debugPrint('Image pick failed: $e');
    }
    if (picked == null || !mounted) return;
    setState(() => _busy = _Busy.preparing);
    try {
      final dir = await _workDir();
      await Directory(p.join(dir.path, 'sides')).create(recursive: true);
      final out = await ScanImages.prepare(
        source: picked.path,
        outPath: p.join(dir.path, 'sides', 'photo_${DateTime.now().microsecondsSinceEpoch}.jpg'),
        maxLongSide: 2000,
        quality: 92,
      );
      if (!mounted) return;
      setState(() => _busy = _Busy.none);
      await _adopt(side, out.path);
    } catch (e) {
      debugPrint('Preparing picked photo failed: $e');
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _adopt(CardSide side, String path) async {
    final page = ScanPage(_nextId++, path);
    try {
      _sizes[page.id] = await ScanImages.sizeOf(path);
    } catch (_) {
      _sizes[page.id] = (width: 856, height: 540);
    }
    if (!mounted) return;
    HapticFeedback.lightImpact();
    _setSide(side, page);
  }

  void _setSide(CardSide side, ScanPage page) {
    final l = AppLocalizations.of(context);
    setState(() {
      if (side == CardSide.front) {
        _front = page;
      } else {
        _back = page;
      }
      _dirty = true;
      _error = null;
      if (_defaultName.isEmpty) {
        _defaultName = defaultScanName(l.idCardFilePrefix, DateTime.now());
        if (_name.text.trim().isEmpty) _name.text = _defaultName;
      }
    });
  }

  void _rotate(CardSide side) {
    HapticFeedback.selectionClick();
    setState(() {
      if (side == CardSide.front) {
        _front = _front?.rotated(1);
      } else {
        _back = _back?.rotated(1);
      }
      _dirty = true;
    });
  }

  void _remove(CardSide side) {
    setState(() {
      if (side == CardSide.front) {
        _front = _back;
        _back = null;
      } else {
        _back = null;
      }
    });
  }

  void _swap() {
    HapticFeedback.selectionClick();
    setState(() {
      final f = _front;
      _front = _back;
      _back = f;
      _dirty = true;
    });
  }

  // ── Output ──────────────────────────────────────────────────────────────

  List<ScanPage> get _sides => [?_front, ?_back];

  ({int width, int height}) _uprightSize(ScanPage page) {
    final s = _sizes[page.id] ?? (width: 856, height: 540);
    return page.turns.isOdd ? (width: s.height, height: s.width) : s;
  }

  Future<PreparedImage> _prepare(ScanPage page) {
    final key = '${page.id}_${page.turns}';
    final existing = _prepared[key];
    if (existing != null) return existing;
    final job = () async {
      final dir = await _workDir();
      return ScanImages.prepare(
        source: page.path,
        outPath: p.join(dir.path, 'side_$key.jpg'),
        turns: page.turns,
        maxLongSide: 1800,
        quality: 92,
        reuseOriginal: true,
      );
    }();
    _prepared[key] = job;
    job.then<void>((_) {}, onError: (Object _) => _prepared.remove(key)).ignore();
    return job;
  }

  String _fileName(AppLocalizations l) {
    final fallback = _defaultName.isEmpty ? defaultScanName(l.idCardFilePrefix, DateTime.now()) : _defaultName;
    return sanitizeFileName(_name.text, fallback: fallback);
  }

  String _signature(AppLocalizations l, String kind) =>
      [kind, for (final s in _sides) s.ocrKey, _paper.name, _mode.name, _labels, _fileName(l), l.localeName].join('|');

  Future<List<IdCardImage>> _preparedSides() async => [
    for (final side in _sides)
      await _prepare(side).then((img) => IdCardImage(path: img.path, width: img.width, height: img.height)),
  ];

  Future<String?> _buildPdf() async {
    final l = AppLocalizations.of(context);
    final direction = Directionality.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_front == null) return null;
    final signature = _signature(l, 'pdf');
    final cached = _pdf;
    if (cached != null && cached.signature == signature && File(cached.path).existsSync()) return cached.path;
    setState(() => _busy = _Busy.preparing);
    try {
      final sides = await _preparedSides();
      final labels = <IdCardLabelBitmap>[];
      if (_labels) {
        final texts = [l.idCardFrontLabel, l.idCardBackLabel];
        for (var i = 0; i < sides.length; i++) {
          labels.add(await renderIdCardLabel(texts[i], direction));
        }
      }
      final name = _fileName(l);
      final dir = await _workDir();
      final outDir = await Directory(p.join(dir.path, 'out_${DateTime.now().microsecondsSinceEpoch}')).create();
      final path = await compute(
        _buildPdfInBackground,
        IdCardPdfJob(
          paper: paperFor(_paper),
          mode: _mode,
          sides: sides,
          labels: labels,
          outPath: p.join(outDir.path, '$name.pdf'),
          title: name,
        ),
      );
      _pdf = (signature: signature, path: path);
      return path;
    } catch (e) {
      debugPrint('ID card PDF failed: $e');
      messenger.showSnackBar(SnackBar(content: Text(l.docScanExportFailed)));
      return null;
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<String?> _buildJpg() async {
    final l = AppLocalizations.of(context);
    final direction = Directionality.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_front == null) return null;
    final signature = _signature(l, 'jpg');
    final cached = _jpg;
    if (cached != null && cached.signature == signature && File(cached.path).existsSync()) return cached.path;
    setState(() => _busy = _Busy.preparing);
    try {
      final sides = await _preparedSides();
      final bytes = await composeIdCardJpg(
        sides: sides,
        labels: _labels ? [l.idCardFrontLabel, l.idCardBackLabel].sublist(0, sides.length) : null,
        direction: direction,
      );
      final dir = await _workDir();
      final outDir = await Directory(p.join(dir.path, 'out_${DateTime.now().microsecondsSinceEpoch}')).create();
      final file = await File(p.join(outDir.path, '${_fileName(l)}.jpg')).writeAsBytes(bytes, flush: true);
      _jpg = (signature: signature, path: file.path);
      return file.path;
    } catch (e) {
      debugPrint('ID card JPG failed: $e');
      messenger.showSnackBar(SnackBar(content: Text(l.docScanExportFailed)));
      return null;
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
  }

  Future<void> _savePdf() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ads = ref.read(adsServiceProvider);
    final path = await _buildPdf();
    if (path == null || !mounted) return;
    setState(() => _busy = _Busy.saving);
    SaveOutcome? outcome;
    try {
      outcome = await FileUtils.saveToDownloads(
        sourcePath: path,
        fileName: p.basenameWithoutExtension(path),
        ext: 'pdf',
        toolId: 'id_card_scan',
      );
      _dirty = false;
    } catch (e) {
      debugPrint('Saving ID card PDF failed: $e');
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (outcome) {
          SaveOutcome.downloaded => l.docScanPdfSaved,
          SaveOutcome.sharedFallback => l.pdfToolsSharedInstead,
          null => l.commonSaveFailed,
        }),
      ),
    );
    if (outcome != null) await ads.showInterstitialIfAllowed();
  }

  Future<void> _saveJpg() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ads = ref.read(adsServiceProvider);
    final path = await _buildJpg();
    if (path == null || !mounted) return;
    setState(() => _busy = _Busy.saving);
    var ok = false;
    try {
      ok = await FileUtils.saveImageToGallery(
        bytes: await File(path).readAsBytes(),
        fileName: p.basename(path),
        toolId: 'id_card_scan',
      );
      if (ok) _dirty = false;
    } catch (e) {
      debugPrint('Saving ID card JPG failed: $e');
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
    messenger.showSnackBar(SnackBar(content: Text(ok ? l.idCardImageSaved : l.commonSaveFailed)));
    if (ok) await ads.showInterstitialIfAllowed();
  }

  Future<void> _share() async {
    final l = AppLocalizations.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 8),
              child: Text(
                l.idCardShareTitle,
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_rounded, color: _accent),
              title: Text(l.idCardSharePdf),
              onTap: () => Navigator.of(ctx).pop('pdf'),
            ),
            ListTile(
              leading: const Icon(Icons.image_rounded, color: _accent),
              title: Text(l.idCardShareJpg),
              onTap: () => Navigator.of(ctx).pop('jpg'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final path = choice == 'pdf' ? await _buildPdf() : await _buildJpg();
    if (path == null || !mounted) return;
    await Share.shareXFiles([XFile(path, mimeType: choice == 'pdf' ? 'application/pdf' : 'image/jpeg')]);
  }

  Future<void> _print() async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final path = await _buildPdf();
    if (path == null || !mounted) return;
    final paper = paperFor(_paper);
    try {
      final bytes = await File(path).readAsBytes();
      await Printing.layoutPdf(
        onLayout: (_) async => bytes,
        name: p.basenameWithoutExtension(path),
        format: PdfPageFormat(mmToPt(paper.width), mmToPt(paper.height)),
        dynamicLayout: false,
      );
    } catch (e) {
      debugPrint('Printing failed: $e');
      messenger.showSnackBar(SnackBar(content: Text(l.idCardPrintFailed)));
    }
  }

  Future<void> _onPop(bool didPop, Object? _) async {
    if (didPop) return;
    if (await confirmDiscardScan(context) && mounted) {
      _dirty = false;
      Navigator.of(context).pop();
    }
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final front = _front;
    return PopScope(
      canPop: !_dirty || front == null,
      onPopInvokedWithResult: _onPop,
      child: ToolScaffold(
        title: l.toolIdCardScanTitle,
        accentColor: _accent,
        bottomBar: _bottomBar(l),
        body: AbsorbPointer(
          absorbing: _isBusy,
          child: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
            children: [
              // Errors go first so they are seen even with the hero showing.
              if (_error != null) ...[
                ScanInlineError(message: _error!(l)),
                if (_scannerFailed)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                      onPressed: () => _pickPhoto(_front == null ? CardSide.front : CardSide.back),
                      icon: const Icon(Icons.photo_library_rounded),
                      label: Text(l.idCardFromGallery),
                    ),
                  ),
                const SizedBox(height: 12),
              ],
              if (front == null) ...[
                ScanHeroCard(
                  accent: _accent,
                  illustration: const SizedBox(width: 150, child: IdCardArt(color: _accent)),
                  title: l.idCardIntroTitle,
                  body: l.idCardIntro,
                  badges: [
                    (Icons.crop_rounded, l.docScanBadgeEdges),
                    (Icons.straighten_rounded, l.idCardActual),
                    (Icons.lock_rounded, l.docScanBadgeOffline),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              _slots(l),
              if (front != null) ...[const SizedBox(height: 16), _layoutPanel(l)],
              if (_back == null) ...[const SizedBox(height: 16), _tipsPanel(l)],
            ],
          ),
        ),
      ),
    );
  }

  Widget _slots(AppLocalizations l) {
    final activeSide = _front == null ? CardSide.front : (_back == null ? CardSide.back : null);
    Widget slot(CardSide side) {
      final page = side == CardSide.front ? _front : _back;
      return IdCardSlot(
        side: side,
        accent: _accent,
        title: side == CardSide.front ? l.idCardFront : l.idCardBack,
        step: side == CardSide.front ? 1 : 2,
        stepLabel: activeSide == side ? l.idCardStepOf(side == CardSide.front ? 1 : 2) : null,
        emptyLabel: side == CardSide.front ? l.idCardScanFront : l.idCardScanBack,
        imagePath: page?.path,
        turns: page?.turns ?? 0,
        imageSize: page == null ? null : _sizes[page.id],
        active: activeSide == side,
        busy: _scanningSide == side,
        enabled: side == CardSide.front || _front != null,
        onCapture: () => _capture(side),
        actions: page == null
            ? const []
            : [
                IdCardSlotAction(Icons.rotate_right_rounded, l.idCardRotate, () => _rotate(side)),
                IdCardSlotAction(Icons.camera_alt_rounded, l.idCardRetake, () => _capture(side)),
                if (side == CardSide.back || _back != null)
                  IdCardSlotAction(Icons.delete_outline_rounded, l.idCardRemove, () => _remove(side)),
              ],
      );
    }

    return Column(
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 300 && MediaQuery.textScalerOf(context).scale(1) <= 1.3;
            if (!wide) return Column(children: [slot(CardSide.front), const SizedBox(height: 16), slot(CardSide.back)]);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: slot(CardSide.front)),
                const SizedBox(width: 12),
                Expanded(child: slot(CardSide.back)),
              ],
            );
          },
        ),
        if (_front != null && _back != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: _accent, minimumSize: const Size(48, 48)),
              onPressed: _swap,
              icon: const Icon(Icons.swap_horiz_rounded),
              label: Text(l.idCardSwap),
            ),
          ),
        if (_front != null && _back == null)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 8),
            child: Text(
              l.idCardBackOptional,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Widget _layoutPanel(AppLocalizations l) {
    final sides = _sides;
    final sizes = [for (final s in sides) _uprightSize(s)];
    return ScanPanel(
      accent: _accent,
      title: l.idCardLayoutTitle,
      icon: Icons.dashboard_customize_rounded,
      children: [
        Center(
          child: IdCardSheetPreview(
            paper: paperFor(_paper),
            mode: _mode,
            labels: _labels ? [l.idCardFrontLabel, l.idCardBackLabel].sublist(0, sides.length) : null,
            imagePaths: [for (final s in sides) s.path],
            turns: [for (final s in sides) s.turns],
            sizes: sizes,
            semanticLabel: l.idCardPreview,
          ),
        ),
        const SizedBox(height: 16),
        ScanChoiceRow<CardPaper>(
          label: l.idCardPaper,
          values: CardPaper.values,
          selected: _paper,
          accent: _accent,
          labelOf: (v) => v == CardPaper.a4 ? l.docScanSizeA4 : l.docScanSizeLetter,
          onSelected: (v) => setState(() => _paper = v),
        ),
        ScanChoiceRow<CardSizeMode>(
          label: l.idCardSize,
          values: CardSizeMode.values,
          selected: _mode,
          accent: _accent,
          labelOf: (v) => v == CardSizeMode.actual ? l.idCardActual : l.idCardFitWidth,
          iconOf: (v) => v == CardSizeMode.actual ? Icons.straighten_rounded : Icons.fit_screen_rounded,
          hint: _mode == CardSizeMode.actual ? l.idCardActualHint : l.idCardFitHint,
          onSelected: (v) => setState(() => _mode = v),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          activeTrackColor: _accent,
          secondary: const Icon(Icons.label_outline_rounded, color: _accent),
          title: Text(l.idCardLabels, style: const TextStyle(fontWeight: FontWeight.w700)),
          value: _labels,
          onChanged: (v) => setState(() => _labels = v),
        ),
        const SizedBox(height: 8),
        ScanFileNameField(controller: _name, extension: 'pdf', label: l.docScanFileName),
      ],
    );
  }

  Widget _tipsPanel(AppLocalizations l) {
    final theme = Theme.of(context);
    Widget tip(IconData icon, String text) => Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: _accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 19, color: _accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(top: 7),
              child: Text(text, style: theme.textTheme.bodyMedium),
            ),
          ),
        ],
      ),
    );
    return ScanPanel(
      accent: _accent,
      title: l.idCardTipsTitle,
      icon: Icons.lightbulb_outline_rounded,
      children: [
        tip(Icons.layers_rounded, l.idCardTipFlat),
        tip(Icons.wb_sunny_rounded, l.idCardTipLight),
        tip(Icons.crop_free_rounded, l.idCardTipEdges),
      ],
    );
  }

  Widget _bottomBar(AppLocalizations l) {
    final theme = Theme.of(context);
    final front = _front;
    final back = _back;
    final busyLabel = switch (_busy) {
      _Busy.none => null,
      _Busy.scanning => l.docScanScanning,
      _Busy.preparing => l.commonWorking,
      _Busy.saving => l.docScanBusySaving,
    };

    Widget primary;
    if (front == null) {
      primary = PremiumButton(
        label: l.idCardScanFront,
        icon: Icons.camera_alt_rounded,
        accent: _accent,
        onPressed: _isBusy ? null : () => _capture(CardSide.front),
      );
    } else if (back == null) {
      primary = PremiumButton(
        label: l.idCardScanBack,
        icon: Icons.flip_rounded,
        accent: _accent,
        onPressed: _isBusy ? null : () => _capture(CardSide.back),
      );
    } else {
      primary = PremiumButton(
        label: l.docScanSavePdf,
        icon: Icons.download_rounded,
        accent: _accent,
        onPressed: _isBusy ? null : _savePdf,
      );
    }

    return Material(
      color: theme.colorScheme.surface.withValues(alpha: 0.97),
      elevation: 8,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              child: busyLabel == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 10),
                      child: ScanBusyLine(label: busyLabel, accent: _accent),
                    ),
            ),
            primary,
            if (front != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  if (back == null)
                    Expanded(
                      child: IdCardCompactAction(
                        icon: Icons.picture_as_pdf_rounded,
                        label: l.docScanSavePdf,
                        accent: _accent,
                        onTap: _isBusy ? null : _savePdf,
                      ),
                    ),
                  Expanded(
                    child: IdCardCompactAction(
                      icon: Icons.image_rounded,
                      label: l.idCardSaveJpg,
                      accent: _accent,
                      onTap: _isBusy ? null : _saveJpg,
                    ),
                  ),
                  Expanded(
                    child: IdCardCompactAction(
                      icon: Icons.share_rounded,
                      label: l.commonShare,
                      accent: _accent,
                      onTap: _isBusy ? null : _share,
                    ),
                  ),
                  Expanded(
                    child: IdCardCompactAction(
                      icon: Icons.print_rounded,
                      label: l.idCardPrint,
                      accent: _accent,
                      onTap: _isBusy ? null : _print,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
