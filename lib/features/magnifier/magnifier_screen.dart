import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/permission_service.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/magnifier/magnifier_logic.dart';
import 'package:utility_toolbox/core/widgets/device_permission_prompt.dart';
import 'package:utility_toolbox/core/platform/keep_awake.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Live camera magnifier for small print: big zoom slider and pinch, light,
/// freeze (the last camera frame stays on screen and can be enlarged and
/// moved with the fingers), and reading colour filters.
///
/// Uses mobile_scanner's CameraX preview. Barcode analysis can't be switched
/// off there, so it is limited to QR codes and one frame a minute.
class MagnifierScreen extends ConsumerStatefulWidget {
  const MagnifierScreen({super.key});

  @override
  ConsumerState<MagnifierScreen> createState() => _MagnifierScreenState();
}

class _MagnifierScreenState extends ConsumerState<MagnifierScreen> with WidgetsBindingObserver {
  static const _accent = Color(0xFFF57C00);
  static const _highlight = Color(0xFFFFD54F);
  static const _kZoom = 'magnifier_zoom';
  static const _kFilter = 'magnifier_filter';

  final _scannerKey = GlobalKey();

  MobileScannerController? _controller;
  _ZoomDriver? _zoomDriver;
  PermissionOutcome? _permission;

  double _zoom = defaultZoom;
  MagnifierFilter _filter = MagnifierFilter.normal;
  bool _showFilters = false;
  bool _wantTorch = false;
  bool _wasRunning = false;

  bool _frozen = false;
  bool _freezeBusy = false;
  ViewTransform _view = ViewTransform.identity;
  Size _viewport = Size.zero;

  // Gesture start state.
  double _pinchStartZoom = 0;
  ViewTransform _gestureStartView = ViewTransform.identity;
  Offset _gestureStartFocal = Offset.zero;

  bool _showLiveHint = true;
  Timer? _hintTimer;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    await _loadPrefs();
    if (mounted) await _checkPermission(request: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _saveTimer?.cancel();
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    KeepAwake.set(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    switch (state) {
      case AppLifecycleState.resumed:
        if (_permission != PermissionOutcome.granted) {
          _checkPermission(request: false);
          return;
        }
        KeepAwake.set(true);
        if (controller != null && !controller.value.isRunning) {
          // A frozen picture doesn't survive the trip to the background.
          setState(() {
            _frozen = false;
            _view = ViewTransform.identity;
          });
          _startCamera();
        }
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        KeepAwake.set(false);
        if (controller != null && controller.value.isRunning) {
          unawaited(controller.stop().catchError((Object _) {}));
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  // ── Setup ───────────────────────────────────────────────────────────────

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _zoom = clampZoom(prefs.getDouble(_kZoom) ?? defaultZoom);
      final f = prefs.getInt(_kFilter) ?? 0;
      _filter = MagnifierFilter.values[f.clamp(0, MagnifierFilter.values.length - 1)];
    } catch (e) {
      debugPrint('Magnifier prefs load failed: $e');
    }
  }

  void _savePrefsSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble(_kZoom, _zoom);
        await prefs.setInt(_kFilter, _filter.index);
      } catch (e) {
        debugPrint('Magnifier prefs save failed: $e');
      }
    });
  }

  Future<void> _checkPermission({required bool request}) async {
    PermissionOutcome outcome;
    if (request) {
      outcome = await ref.read(permissionServiceProvider).requestCamera();
    } else {
      try {
        final status = await Permission.camera.status;
        outcome = status.isGranted
            ? PermissionOutcome.granted
            : status.isPermanentlyDenied
            ? PermissionOutcome.permanentlyDenied
            : PermissionOutcome.denied;
      } catch (_) {
        outcome = PermissionOutcome.denied;
      }
    }
    if (!mounted) return;
    setState(() {
      _permission = outcome;
      if (outcome == PermissionOutcome.granted && _controller == null) {
        final controller = MobileScannerController(
          // We only want the picture. Analysis can't be turned off, so keep
          // ML Kit to one format and one frame a minute.
          formats: const [BarcodeFormat.qrCode],
          detectionSpeed: DetectionSpeed.normal,
          detectionTimeoutMs: 60000,
          initialZoom: _zoom,
        );
        controller.addListener(_onControllerChanged);
        _controller = controller;
        _zoomDriver = _ZoomDriver(controller);
      }
    });
    if (outcome == PermissionOutcome.granted) {
      KeepAwake.set(true);
      _restartHintTimer();
    }
  }

  void _startCamera() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    unawaited(controller.start().catchError((Object _) {}));
  }

  /// After every (re)start CameraX comes back at its default zoom with the
  /// light off: put back what the user had.
  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    final v = controller.value;
    if (v.isRunning && !_wasRunning) {
      _zoomDriver?.set(_zoom);
      if (_wantTorch && v.torchState == TorchState.off) {
        unawaited(controller.toggleTorch().catchError((Object _) {}));
      }
    }
    _wasRunning = v.isRunning;
  }

  void _restartHintTimer() {
    _hintTimer?.cancel();
    setState(() => _showLiveHint = true);
    _hintTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _showLiveHint = false);
    });
  }

  // ── Actions ─────────────────────────────────────────────────────────────

  void _setZoom(double z, {bool save = true}) {
    final next = clampZoom(z);
    if ((next - _zoom).abs() < 0.001) return;
    setState(() => _zoom = next);
    _zoomDriver?.set(next);
    if (save) _savePrefsSoon();
  }

  /// − / + buttons: camera zoom when live, picture zoom when frozen.
  void _step(int direction) {
    HapticFeedback.selectionClick();
    if (_frozen) {
      _setPictureScale(_view.scale + direction * 0.5);
    } else {
      _setZoom(stepZoom(_zoom, direction));
    }
  }

  /// Picture zoom about the middle of the screen (frozen mode).
  void _setPictureScale(double scale) {
    final centre = _viewport.center(Offset.zero);
    setState(() {
      _view = ViewTransform.fromGesture(
        start: _view,
        startFocal: centre,
        focal: centre,
        gestureScale: scale / _view.scale,
        viewport: _viewport,
      );
    });
  }

  Future<void> _toggleTorch() async {
    final controller = _controller;
    if (controller == null || _frozen) return;
    HapticFeedback.selectionClick();
    _wantTorch = controller.value.torchState != TorchState.on;
    try {
      await controller.toggleTorch();
    } catch (e) {
      debugPrint('Magnifier torch failed: $e');
    }
  }

  Future<void> _toggleFreeze() async {
    final controller = _controller;
    if (controller == null || _freezeBusy) return;
    HapticFeedback.mediumImpact();
    _freezeBusy = true;
    try {
      if (_frozen) {
        setState(() {
          _frozen = false;
          _view = ViewTransform.identity;
        });
        await controller.start();
      } else {
        if (!controller.value.isRunning) return;
        // pause() stops the camera but leaves the last frame on the texture.
        await controller.pause();
        if (mounted) {
          setState(() {
            _frozen = true;
            _view = ViewTransform.identity;
          });
        }
      }
    } catch (e) {
      debugPrint('Magnifier freeze failed: $e');
    } finally {
      _freezeBusy = false;
    }
  }

  void _selectFilter(MagnifierFilter f) {
    HapticFeedback.selectionClick();
    setState(() => _filter = f);
    _savePrefsSoon();
  }

  // ── Gestures on the picture ─────────────────────────────────────────────

  void _onScaleStart(ScaleStartDetails d) {
    _pinchStartZoom = _zoom;
    _gestureStartView = _view;
    _gestureStartFocal = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_frozen) {
      setState(() {
        _view = ViewTransform.fromGesture(
          start: _gestureStartView,
          startFocal: _gestureStartFocal,
          focal: d.localFocalPoint,
          gestureScale: d.scale,
          viewport: _viewport,
        );
      });
    } else if (d.pointerCount >= 2) {
      _setZoom(pinchZoom(_pinchStartZoom, d.scale), save: false);
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (!_frozen) _savePrefsSoon();
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final permission = _permission;
    final controller = _controller;
    Widget body;
    if (permission == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (permission != PermissionOutcome.granted || controller == null) {
      body = DevicePermissionPrompt(
        icon: Icons.photo_camera_rounded,
        accent: _accent,
        title: l.magnifierAllowTitle,
        body: l.magnifierAllowBody,
        allowLabel: l.magnifierAllowButton,
        permanentlyDenied: permission == PermissionOutcome.permanentlyDenied,
        deniedBody: l.magnifierDeniedBody,
        onAllow: () => _checkPermission(request: true),
        onOpenSettings: () => ref.read(permissionServiceProvider).openSettings(),
      );
    } else {
      body = _buildMagnifier(context, l, controller);
    }
    return ToolScaffold(
      title: l.toolMagnifierTitle,
      accentColor: _accent,
      resizeToAvoidBottomInset: false,
      body: body,
    );
  }

  Widget _buildMagnifier(BuildContext context, AppLocalizations l, MobileScannerController controller) {
    return ColoredBox(
      color: Colors.black,
      child: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(child: _buildPreview(l, controller)),
                PositionedDirectional(
                  top: 12,
                  start: 16,
                  end: 16,
                  child: _HintChip(
                    visible: _frozen || _showLiveHint,
                    icon: _frozen ? Icons.ac_unit_rounded : Icons.pinch_rounded,
                    text: _frozen ? l.magnifierFrozenHint : l.magnifierLiveHint,
                  ),
                ),
              ],
            ),
          ),
          _buildControls(context, l, controller),
        ],
      ),
    );
  }

  Widget _buildPreview(AppLocalizations l, MobileScannerController controller) {
    Widget preview = MobileScanner(
      key: _scannerKey,
      controller: controller,
      tapToFocus: true,
      placeholderBuilder: (_) => const ColoredBox(
        color: Colors.black,
        child: Center(child: CircularProgressIndicator(color: Colors.white)),
      ),
      errorBuilder: (context, error) => _CameraError(
        message: l.magnifierCameraError,
        retryLabel: l.commonRetry,
        onRetry: _startCamera,
      ),
    );
    final matrix = filterMatrix(_filter);
    // The GlobalKey keeps the camera widget alive when the filter wrapper
    // comes and goes (no filter = no extra layer, cheaper on old phones).
    if (matrix != null) preview = ColorFiltered(colorFilter: ColorFilter.matrix(matrix), child: preview);

    return LayoutBuilder(
      builder: (context, c) {
        _viewport = c.biggest;
        final m = Matrix4.identity()
          ..translateByDouble(_view.offset.dx, _view.offset.dy, 0, 1)
          ..scaleByDouble(_view.scale, _view.scale, 1, 1);
        return Semantics(
          image: true,
          label: _frozen ? l.magnifierFrozenHint : l.magnifierLiveHint,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            child: ClipRect(child: Transform(transform: m, child: preview)),
          ),
        );
      },
    );
  }

  Widget _buildControls(BuildContext context, AppLocalizations l, MobileScannerController controller) {
    final theme = Theme.of(context);
    final zoomValue = _frozen ? (_view.scale - 1) / (ViewTransform.maxScale - 1) : _zoom;
    final zoomText = _frozen ? l.magnifierPictureZoom(_view.scale.toStringAsFixed(1)) : l.magnifierZoomLevel(zoomPercent(_zoom));
    final canZoomOut = _frozen ? _view.scale > 1.001 : _zoom > 0.001;
    final canZoomIn = _frozen ? _view.scale < ViewTransform.maxScale - 0.001 : _zoom < 0.999;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF111214),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
      child: Theme(
        // Controls sit on the camera, so they are always light-on-dark and
        // high contrast whatever the app theme is.
        data: ThemeData.dark(useMaterial3: true).copyWith(
          textTheme: theme.textTheme.apply(bodyColor: Colors.white, displayColor: Colors.white),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topCenter,
              child: _showFilters
                  ? Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final f in MagnifierFilter.values)
                            Expanded(
                              child: _FilterSwatch(
                                filter: f,
                                label: _filterLabel(l, f),
                                selected: f == _filter,
                                onTap: () => _selectFilter(f),
                              ),
                            ),
                        ],
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            Text(
              zoomText,
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
            ),
            Row(
              children: [
                _RoundButton(
                  icon: Icons.zoom_out_rounded,
                  tooltip: l.magnifierZoomOut,
                  onTap: canZoomOut ? () => _step(-1) : null,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 8,
                      activeTrackColor: _highlight,
                      inactiveTrackColor: Colors.white24,
                      thumbColor: _highlight,
                      overlayColor: _highlight.withValues(alpha: 0.2),
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 14),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 26),
                    ),
                    child: Slider(
                      value: zoomValue.clamp(0.0, 1.0),
                      semanticFormatterCallback: (_) => zoomText,
                      onChanged: (v) => _frozen
                          ? _setPictureScale(1 + v * (ViewTransform.maxScale - 1))
                          : _setZoom(v, save: false),
                      onChangeEnd: (_) => _savePrefsSoon(),
                    ),
                  ),
                ),
                _RoundButton(
                  icon: Icons.zoom_in_rounded,
                  tooltip: l.magnifierZoomIn,
                  onTap: canZoomIn ? () => _step(1) : null,
                ),
              ],
            ),
            const SizedBox(height: 8),
            ValueListenableBuilder<MobileScannerState>(
              valueListenable: controller,
              builder: (context, state, _) {
                final torchOn = state.torchState == TorchState.on;
                final torchAvailable = state.torchState != TorchState.unavailable;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _BigToggle(
                        icon: torchOn ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded,
                        label: l.magnifierLight,
                        active: torchOn,
                        tooltip: torchAvailable ? null : l.magnifierNoLight,
                        onTap: torchAvailable && state.isRunning && !_frozen ? _toggleTorch : null,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _BigToggle(
                        icon: _frozen ? Icons.play_arrow_rounded : Icons.pause_rounded,
                        label: _frozen ? l.magnifierUnfreeze : l.magnifierFreeze,
                        active: _frozen,
                        onTap: state.isRunning || _frozen ? _toggleFreeze : null,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _BigToggle(
                        icon: Icons.contrast_rounded,
                        label: l.magnifierColors,
                        active: _showFilters || _filter != MagnifierFilter.normal,
                        expanded: _showFilters,
                        onTap: () => setState(() => _showFilters = !_showFilters),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

String _filterLabel(AppLocalizations l, MagnifierFilter f) => switch (f) {
  MagnifierFilter.normal => l.magnifierFilterNormal,
  MagnifierFilter.highContrast => l.magnifierFilterHighContrast,
  MagnifierFilter.inverted => l.magnifierFilterInverted,
  MagnifierFilter.blackOnYellow => l.magnifierFilterYellow,
};

/// Sends only the newest zoom wish to the camera, so a fast pinch or slider
/// drag never queues up dozens of platform calls.
class _ZoomDriver {
  _ZoomDriver(this.controller);

  final MobileScannerController controller;
  double? _pending;
  bool _busy = false;

  void set(double zoom) {
    _pending = zoom;
    _pump();
  }

  Future<void> _pump() async {
    if (_busy) return;
    _busy = true;
    try {
      while (_pending != null) {
        final z = _pending!;
        _pending = null;
        if (!controller.value.isRunning) break;
        try {
          await controller.setZoomScale(z);
        } catch (e) {
          debugPrint('Magnifier zoom failed: $e');
        }
      }
    } finally {
      _busy = false;
    }
  }
}

class _HintChip extends StatelessWidget {
  const _HintChip({required this.visible, required this.icon, required this.text});

  final bool visible;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 300),
        opacity: visible ? 1 : 0,
        child: ExcludeSemantics(
          child: Center(
            child: Container(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      text,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                    ),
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

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        excludeSemantics: true,
        child: Material(
          color: enabled ? Colors.white.withValues(alpha: 0.14) : Colors.white.withValues(alpha: 0.05),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 56,
              height: 56,
              child: Icon(icon, size: 30, color: enabled ? Colors.white : Colors.white38),
            ),
          ),
        ),
      ),
    );
  }
}

/// Large labelled toggle: yellow with black text when on, so the state is
/// obvious even for weak eyesight.
class _BigToggle extends StatelessWidget {
  const _BigToggle({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.tooltip,
    this.expanded,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final fg = active ? Colors.black : (enabled ? Colors.white : Colors.white38);
    final bg = active ? _MagnifierScreenState._highlight : Colors.white.withValues(alpha: enabled ? 0.12 : 0.05);
    Widget child = Semantics(
      button: true,
      enabled: enabled,
      toggled: expanded == null ? active : null,
      expanded: expanded,
      label: tooltip == null ? label : '$label. $tooltip',
      excludeSemantics: true,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 72),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 6, vertical: 10),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 30, color: fg),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700, height: 1.15),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) child = Tooltip(message: tooltip!, child: child);
    return child;
  }
}

/// "Aa" drawn in the colours the filter produces, so people see the effect
/// before choosing it.
class _FilterSwatch extends StatelessWidget {
  const _FilterSwatch({required this.filter, required this.label, required this.selected, required this.onTap});

  final MagnifierFilter filter;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Sample: dark print on light paper.
    final paper = applyFilter(filter, const Color(0xFFF2EEE3));
    final ink = applyFilter(filter, const Color(0xFF2A2A2A));
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 4, vertical: 2),
          child: Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                height: 56,
                width: double.infinity,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: paper,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: selected ? _MagnifierScreenState._highlight : Colors.white24,
                    width: selected ? 4 : 1.5,
                  ),
                ),
                child: Text(
                  'Aa',
                  style: TextStyle(color: ink, fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? _MagnifierScreenState._highlight : Colors.white,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  height: 1.15,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CameraError extends StatelessWidget {
  const _CameraError({required this.message, required this.retryLabel, required this.onRetry});

  final String message;
  final String retryLabel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsetsDirectional.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.no_photography_rounded, color: Colors.white70, size: 56),
              const SizedBox(height: 16),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 17, height: 1.4),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _MagnifierScreenState._highlight,
                  foregroundColor: Colors.black,
                  minimumSize: const Size(140, 52),
                ),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(retryLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
