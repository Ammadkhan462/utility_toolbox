import 'package:flutter/material.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Friendly "why we need the camera / microphone" page shown before the
/// system dialog, and again (with an Open Settings button) when access was
/// turned off for good. Shared by the Sound Meter and the Magnifier.
class DevicePermissionPrompt extends StatelessWidget {
  const DevicePermissionPrompt({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.body,
    required this.allowLabel,
    required this.permanentlyDenied,
    required this.deniedBody,
    required this.onAllow,
    required this.onOpenSettings,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String body;
  final String allowLabel;

  /// Access was refused with "don't ask again": only Settings can fix it.
  final bool permanentlyDenied;
  final String deniedBody;
  final VoidCallback onAllow;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(28, 24, 28, 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 112,
                  height: 112,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [accent, Color.lerp(accent, Colors.white, 0.35)!],
                    ),
                    boxShadow: [
                      BoxShadow(color: accent.withValues(alpha: 0.35), blurRadius: 28, offset: const Offset(0, 10)),
                    ],
                  ),
                  child: Icon(icon, size: 56, color: Colors.white),
                ),
              ),
              const SizedBox(height: 28),
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.5),
              ),
              if (permanentlyDenied) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsetsDirectional.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.block_rounded, color: theme.colorScheme.onErrorContainer),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(deniedBody, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 28),
              PremiumButton(
                label: permanentlyDenied ? l.commonOpenSettings : allowLabel,
                icon: permanentlyDenied ? Icons.settings_rounded : icon,
                accent: accent,
                onPressed: permanentlyDenied ? onOpenSettings : onAllow,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
