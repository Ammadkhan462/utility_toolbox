import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:utility_toolbox/core/files/output_record.dart';
import 'package:utility_toolbox/core/files/outputs_providers.dart';
import 'package:utility_toolbox/core/platform/system_bridge.dart';
import 'package:utility_toolbox/core/routing/app_routes.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/features/home/widgets/recent_files_logic.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// Newest My Files entries for the home strip. Recomputed only when the My
/// Files list changes; the existence check is a cheap stat per plain path.
final recentFilesProvider = Provider<List<OutputRecord>>((ref) {
  return pickRecentFiles(
    ref.watch(outputsProvider),
    exists: (path) {
      try {
        return File(path).existsSync();
      } catch (_) {
        return false;
      }
    },
  );
});

/// Readable local copies of `content://` files (Downloads/Pictures), so a
/// thumbnail is copied once per session rather than on every rebuild. The
/// native side clears its copies after a day, hence the existence check.
class _LocalCopies {
  static final _paths = <String, String>{};
  static final _pending = <String, Future<String?>>{};

  static String? cached(String location) {
    if (!location.startsWith('content://')) return location;
    final p = _paths[location];
    if (p != null && File(p).existsSync()) return p;
    return null;
  }

  static Future<String?> resolve(String location) {
    if (!location.startsWith('content://')) {
      return Future.value(File(location).existsSync() ? location : null);
    }
    final hit = cached(location);
    if (hit != null) return Future.value(hit);
    return _pending[location] ??= SystemBridge.instance
        .localCopy(location)
        .then((p) {
          if (p != null) _paths[location] = p;
          return p;
        })
        .whenComplete(() => _pending.remove(location));
  }
}

/// "Recent files" row on the Tools tab: thumbnails for images, a light icon
/// card for PDFs and other files, name and "2 h ago". Hidden when empty.
class RecentFilesSection extends ConsumerWidget {
  const RecentFilesSection({super.key, this.onSeeAll});

  /// Switches to the My Files tab.
  final VoidCallback? onSeeAll;

  static const double cardWidth = 112;
  static const double thumbHeight = 84;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final records = ref.watch(recentFilesProvider);
    if (records.isEmpty) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final nameStyle = theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.25,
    );
    final timeStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.25,
    );
    // Tall enough for both text lines at any font scale.
    final height =
        thumbHeight +
        8 +
        scaler.scale(nameStyle?.fontSize ?? 14) * 1.3 +
        2 +
        scaler.scale(timeStyle?.fontSize ?? 11) * 1.3 +
        10;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 8, 6),
          child: Row(
            children: [
              Icon(
                Icons.folder_copy_rounded,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    l.homeRecentFiles,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              if (onSeeAll != null)
                TextButton(
                  onPressed: onSeeAll,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                  child: Text(l.homeRecentFilesSeeAll),
                ),
            ],
          ),
        ),
        SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: records.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) => _RecentFileCard(
              key: ValueKey(records[i].id),
              record: records[i],
              nameStyle: nameStyle,
              timeStyle: timeStyle,
            ),
          ),
        ),
      ],
    );
  }
}

DateTime _lastTap = DateTime.fromMillisecondsSinceEpoch(0);

class _RecentFileCard extends ConsumerStatefulWidget {
  const _RecentFileCard({
    super.key,
    required this.record,
    required this.nameStyle,
    required this.timeStyle,
  });

  final OutputRecord record;
  final TextStyle? nameStyle;
  final TextStyle? timeStyle;

  @override
  ConsumerState<_RecentFileCard> createState() => _RecentFileCardState();
}

class _RecentFileCardState extends ConsumerState<_RecentFileCard> {
  bool _busy = false;

  OutputRecord get record => widget.record;

  Future<void> _open() async {
    final now = DateTime.now();
    if (_busy || now.difference(_lastTap) < const Duration(milliseconds: 700)) {
      return;
    }
    _lastTap = now;
    final messenger = ScaffoldMessenger.of(context);
    final l = AppLocalizations.of(context);

    if (!record.isPdf && !record.isImage) {
      final ok = await SystemBridge.instance.openFile(
        record.location,
        record.mimeType,
      );
      if (!ok) _showFailed(messenger, l);
      return;
    }

    // PDFs and images open inside the app, which needs a readable path
    // (content:// files are copied to the cache first).
    setState(() => _busy = true);
    final path = await _LocalCopies.resolve(record.location);
    if (!mounted) return;
    setState(() => _busy = false);
    if (path == null) {
      _showFailed(messenger, l);
      return;
    }
    if (record.isPdf) {
      final reader = ToolRegistry.byId('pdf_reader');
      if (reader == null) {
        await SystemBridge.instance.openFile(record.location, record.mimeType);
        return;
      }
      openTool(
        context,
        ref,
        reader,
        input: ToolInput(paths: [path], kind: InputKind.pdf),
      );
    } else {
      context.push(
        AppRoutes.imageViewer,
        extra: ToolInput(paths: [path], kind: InputKind.image),
      );
    }
  }

  /// Same message as My Files, with a one-tap way to drop the stale entry.
  void _showFailed(ScaffoldMessengerState messenger, AppLocalizations l) {
    final notifier = ref.read(outputsProvider.notifier);
    final id = record.id;
    messenger.showSnackBar(
      SnackBar(
        content: Text(l.fileOpenFailed),
        action: SnackBarAction(
          label: l.fileRemoveFromList,
          onPressed: () => notifier.remove(id),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final when = relativeTimeText(
      relativeTimeOf(record.createdAt, DateTime.now()),
      l,
      () => DateFormat.MMMd(locale).format(record.createdAt),
    );

    return SizedBox(
      width: RecentFilesSection.cardWidth,
      child: Semantics(
        button: true,
        label: '${record.name}, $when',
        onTap: _open,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: RecentFilesSection.cardWidth,
                  height: RecentFilesSection.thumbHeight,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _Thumb(record: record),
                        if (_busy)
                          ColoredBox(
                            color: Colors.black.withValues(alpha: 0.35),
                            child: const Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    record.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: widget.nameStyle,
                  ),
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    when,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: widget.timeStyle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Image thumbnail (decoded small) or a type icon card. No PDF rendering
/// here: the home screen must stay cheap on low-end phones.
class _Thumb extends StatefulWidget {
  const _Thumb({required this.record});

  final OutputRecord record;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  Future<String?>? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_Thumb old) {
    super.didUpdateWidget(old);
    if (old.record.location != widget.record.location) _load();
  }

  void _load() {
    _path = widget.record.isImage
        ? _LocalCopies.resolve(widget.record.location)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    if (!record.isImage) return _IconCard(record: record);
    final cached = _LocalCopies.cached(record.location);
    if (cached != null) return _image(context, cached);
    return FutureBuilder<String?>(
      future: _path,
      builder: (context, snap) {
        final p = snap.data;
        if (p == null) {
          return _IconCard(
            record: record,
            loading: snap.connectionState != ConnectionState.done,
          );
        }
        return _image(context, p);
      },
    );
  }

  Widget _image(BuildContext context, String path) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      cacheWidth: (RecentFilesSection.cardWidth * dpr).round(),
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => _IconCard(record: widget.record),
    );
  }
}

class _IconCard extends StatelessWidget {
  const _IconCard({required this.record, this.loading = false});

  final OutputRecord record;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, color, tag) = record.isPdf
        ? (Icons.picture_as_pdf_rounded, const Color(0xFFFF5C7A), 'PDF')
        : record.isImage
        ? (Icons.image_rounded, const Color(0xFF2ECC8A), null)
        : (
            Icons.insert_drive_file_rounded,
            const Color(0xFF3D9BFF),
            _extension(record.name),
          );
    final dark = theme.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            color.withValues(alpha: dark ? 0.26 : 0.16),
            color.withValues(alpha: dark ? 0.12 : 0.06),
          ],
        ),
      ),
      child: loading
          ? const SizedBox.expand()
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 34, color: color),
                if (tag != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    tag,
                    maxLines: 1,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      color: color,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                    ),
                  ),
                ],
              ],
            ),
    );
  }

  static String? _extension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return null;
    final ext = name.substring(dot + 1).toUpperCase();
    return ext.length <= 4 ? ext : null;
  }
}
