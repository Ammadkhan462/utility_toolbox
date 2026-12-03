import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/permission_service.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/core/widgets/device_permission_prompt.dart';
import 'package:utility_toolbox/core/platform/keep_awake.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_math.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_source.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Live sound level meter. Mic levels come from SoundMeterChannel.kt (one
/// dBFS value per 100 ms); the microphone is only open while the meter is
/// running and on screen. Readings are estimates, which the screen says.
class SoundMeterScreen extends ConsumerStatefulWidget {
  const SoundMeterScreen({super.key});

  @override
  ConsumerState<SoundMeterScreen> createState() => _SoundMeterScreenState();
}

class _SoundMeterScreenState extends ConsumerState<SoundMeterScreen> with WidgetsBindingObserver {
  static const _accent = Color(0xFFE8445F);
  static const _kOffset = 'sound_meter_user_offset';

  final _model = SoundMeterModel();

  /// Bumped on every accepted reading; the gauge, stats and graph listen to
  /// it so readings never rebuild the whole screen.
  final _tick = ValueNotifier<int>(0);

  StreamSubscription<double>? _sub;

  /// null while checking.
  PermissionOutcome? _permission;
  bool _userPaused = false;
  MicError? _error;
  bool _micSilent = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadOffset();
    _checkPermission(request: false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    _tick.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_permission != PermissionOutcome.granted) {
          // Back from Settings: pick up a newly granted permission.
          _checkPermission(request: false);
        } else if (!_userPaused && _error == null) {
          _start();
        }
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        // Never listen in the background (the native side stops too).
        _stop();
        if (mounted) setState(() {});
      case AppLifecycleState.inactive:
        break;
    }
  }

  // ── Calibration ──────────────────────────────────────────────────────────

  Future<void> _loadOffset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getDouble(_kOffset);
      if (v == null || !mounted) return;
      setState(() => _model.userOffset = clampUserOffset(v));
    } catch (e) {
      debugPrint('Sound meter calibration load failed: $e');
    }
  }

  Future<void> _saveOffset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kOffset, _model.userOffset);
    } catch (e) {
      debugPrint('Sound meter calibration save failed: $e');
    }
  }

  // ── Permission + microphone ─────────────────────────────────────────────

  Future<void> _checkPermission({required bool request}) async {
    PermissionOutcome outcome;
    if (request) {
      outcome = await ref.read(permissionServiceProvider).requestMicrophone();
    } else {
      try {
        final status = await Permission.microphone.status;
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
      if (outcome == PermissionOutcome.granted && _error == MicError.permission) _error = null;
    });
    if (outcome == PermissionOutcome.granted && !_userPaused) _start();
  }

  void _start() {
    if (_sub != null || !mounted) return;
    _error = null;
    _micSilent = false;
    _model.restart();
    _sub = const SoundMeterSource().levels().listen(_onLevel, onError: _onError);
    KeepAwake.set(true);
    setState(() {});
  }

  void _stop() {
    _sub?.cancel();
    _sub = null;
    KeepAwake.set(false);
  }

  void _onLevel(double dbfs) {
    final accepted = _model.add(dbfs);
    if (_model.micSilent != _micSilent) {
      setState(() => _micSilent = _model.micSilent);
    }
    if (accepted) _tick.value++;
  }

  void _onError(Object e) {
    _stop();
    if (!mounted) return;
    final error = e is MicError ? e : MicError.unavailable;
    setState(() {
      _error = error;
      if (error == MicError.permission) _permission = PermissionOutcome.denied;
    });
  }

  void _togglePause() {
    HapticFeedback.selectionClick();
    setState(() => _userPaused = !_userPaused);
    if (_userPaused) {
      _stop();
      setState(() {});
    } else {
      _start();
    }
  }

  void _reset() {
    HapticFeedback.lightImpact();
    _model.reset();
    _tick.value++;
  }

  void _retry() {
    setState(() {
      _error = null;
      _userPaused = false;
    });
    _start();
  }

  Future<void> _calibrate() async {
    final before = _model.userOffset;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _CalibrateSheet(
        model: _model,
        tick: _tick,
        accent: _accent,
        onChanged: (v) {
          _model.userOffset = v;
          _tick.value++;
        },
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (_model.userOffset != before) await _saveOffset();
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final permission = _permission;
    Widget body;
    if (permission == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (permission != PermissionOutcome.granted) {
      body = DevicePermissionPrompt(
        icon: Icons.mic_rounded,
        accent: _accent,
        title: l.soundMeterAllowTitle,
        body: l.soundMeterAllowBody,
        allowLabel: l.soundMeterAllowButton,
        permanentlyDenied: permission == PermissionOutcome.permanentlyDenied,
        deniedBody: l.soundMeterDeniedBody,
        onAllow: () => _checkPermission(request: true),
        onOpenSettings: () => ref.read(permissionServiceProvider).openSettings(),
      );
    } else {
      body = _buildMeter(context, l);
    }
    return ToolScaffold(title: l.toolSoundMeterTitle, accentColor: _accent, body: body);
  }

  Widget _buildMeter(BuildContext context, AppLocalizations l) {
    final theme = Theme.of(context);
    final running = _sub != null;
    final error = _error;
    final offset = _model.userOffset;

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 24),
      children: [
        GlassCard(
          accentColor: _accent,
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 16),
          child: Column(
            children: [
              Row(
                children: [
                  _StatusChip(running: running, label: running ? l.soundMeterListening : l.soundMeterPaused),
                  const Spacer(),
                  if (offset != 0)
                    Flexible(
                      child: Text(
                        l.soundMeterCalibrateOffset(_signed(offset)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<int>(
                valueListenable: _tick,
                builder: (context, _, _) => SoundGauge(db: _model.current, peak: _model.max, active: running),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                _Notice(
                  icon: Icons.mic_off_rounded,
                  text: error == MicError.busy ? l.soundMeterMicBusy : l.soundMeterMicUnavailable,
                  error: true,
                  action: TextButton(onPressed: _retry, child: Text(l.commonRetry)),
                ),
              ] else if (_micSilent && running) ...[
                const SizedBox(height: 8),
                _Notice(icon: Icons.mic_off_rounded, text: l.soundMeterMicSilent, error: true),
              ],
              const SizedBox(height: 12),
              ValueListenableBuilder<int>(
                valueListenable: _tick,
                builder: (context, _, _) => IntrinsicHeight(
                  child: Row(
                    children: [
                      Expanded(
                        child: StatTile(label: l.soundMeterMin, value: _model.min, icon: Icons.south_rounded),
                      ),
                      VerticalDivider(color: theme.colorScheme.outlineVariant, width: 1),
                      Expanded(
                        child: StatTile(label: l.soundMeterAvg, value: _model.average, icon: Icons.remove_rounded),
                      ),
                      VerticalDivider(color: theme.colorScheme.outlineVariant, width: 1),
                      Expanded(
                        child: StatTile(label: l.soundMeterMax, value: _model.max, icon: Icons.north_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: PremiumButton(
                label: _userPaused || !running ? l.soundMeterResume : l.soundMeterPause,
                icon: _userPaused || !running ? Icons.play_arrow_rounded : Icons.pause_rounded,
                accent: _accent,
                onPressed: error != null ? _retry : _togglePause,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: PremiumOutlineButton(
                label: l.commonReset,
                icon: Icons.restart_alt_rounded,
                accent: _accent,
                onPressed: _reset,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        GlassCard(
          accentColor: _accent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _CardTitle(icon: Icons.show_chart_rounded, text: l.soundMeterGraphTitle),
              const SizedBox(height: 12),
              ExcludeSemantics(child: LevelGraph(model: _model, repaint: _tick)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        GlassCard(
          accentColor: _accent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CardTitle(icon: Icons.equalizer_rounded, text: l.soundMeterScaleTitle),
              const SizedBox(height: 12),
              ValueListenableBuilder<int>(
                valueListenable: _tick,
                builder: (context, _, _) => ReferenceScale(db: _model.current),
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.hearing_rounded, size: 20, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.soundMeterHearingTip,
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        GlassCard(
          accentColor: _accent,
          padding: EdgeInsets.zero,
          child: ListTile(
            minVerticalPadding: 14,
            leading: const Icon(Icons.tune_rounded),
            title: Text(l.soundMeterCalibrate, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(l.soundMeterCalibrateOffset(_signed(offset))),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _calibrate,
          ),
        ),
        const SizedBox(height: 16),
        _Notice(icon: Icons.info_outline_rounded, text: l.soundMeterDisclaimer),
      ],
    );
  }
}

/// "+3", "0", "−4" (true minus sign reads better than a hyphen).
String _signed(double v) {
  final r = v.round();
  if (r > 0) return '+$r';
  if (r < 0) return '−${-r}';
  return '0';
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.running, required this.label});

  final bool running;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = running ? const Color(0xFFE53935) : theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(running ? Icons.fiber_manual_record_rounded : Icons.pause_rounded, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }
}

class _CardTitle extends StatelessWidget {
  const _CardTitle({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      header: true,
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, this.error = false, this.action});

  final IconData icon;
  final String text;
  final bool error;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = error ? scheme.errorContainer : scheme.secondaryContainer;
    final fg = error ? scheme.onErrorContainer : scheme.onSecondaryContainer;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
      decoration: BoxDecoration(color: bg.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(icon, color: fg),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: TextStyle(color: fg, height: 1.4))),
          if (action != null) action!,
        ],
      ),
    );
  }
}

/// Slider of ±20 dB with the live (calibrated) reading above it, so the user
/// can match a real meter held next to the phone.
class _CalibrateSheet extends StatefulWidget {
  const _CalibrateSheet({required this.model, required this.tick, required this.accent, required this.onChanged});

  final SoundMeterModel model;
  final ValueNotifier<int> tick;
  final Color accent;
  final ValueChanged<double> onChanged;

  @override
  State<_CalibrateSheet> createState() => _CalibrateSheetState();
}

class _CalibrateSheetState extends State<_CalibrateSheet> {
  late double _offset = widget.model.userOffset;

  void _set(double v) {
    final c = clampUserOffset(v.roundToDouble());
    if (c == _offset) return;
    HapticFeedback.selectionClick();
    setState(() => _offset = c);
    widget.onChanged(c);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                l.soundMeterCalibrateTitle,
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l.soundMeterCalibrateBody,
              style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.45),
            ),
            const SizedBox(height: 20),
            ValueListenableBuilder<int>(
              valueListenable: widget.tick,
              builder: (context, _, _) {
                final db = widget.model.current;
                return Text(
                  db == null ? '–' : l.soundMeterDbValue(db.round()),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.displayMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: db == null ? theme.colorScheme.onSurfaceVariant : levelColor(db),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                );
              },
            ),
            const SizedBox(height: 4),
            Text(
              l.soundMeterCalibrateOffset(_signed(_offset)),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton.filledTonal(
                  tooltip: '−1',
                  iconSize: 28,
                  onPressed: _offset <= -maxUserOffset ? null : () => _set(_offset - 1),
                  icon: const Icon(Icons.remove_rounded),
                ),
                Expanded(
                  child: Slider(
                    value: _offset,
                    min: -maxUserOffset,
                    max: maxUserOffset,
                    divisions: (maxUserOffset * 2).round(),
                    activeColor: widget.accent,
                    label: _signed(_offset),
                    semanticFormatterCallback: (v) => l.soundMeterCalibrateOffset(_signed(v)),
                    onChanged: _set,
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: '+1',
                  iconSize: 28,
                  onPressed: _offset >= maxUserOffset ? null : () => _set(_offset + 1),
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _offset == 0 ? null : () => _set(0),
                    child: Text(l.soundMeterCalibrateDefault, textAlign: TextAlign.center),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: widget.accent, foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(context),
                    child: Text(l.commonDone, textAlign: TextAlign.center),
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
