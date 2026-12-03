import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/core/tools/tool_providers.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/empty_state.dart';
import 'package:utility_toolbox/core/widgets/tool_icon.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

const _accent = Color(0xFF3D9BFF);

/// Image tools offered under the photo, in order.
const _imageToolIds = [
  'compress_to_size',
  'image_compressor',
  'image_resizer',
  'passport_photo',
  'bg_remover',
  'image_enhancer',
  'ocr',
  'camera_translate',
  'image_to_pdf',
  'qr_scanner',
];

/// Photos opened with "Open with" from another app: swipe between them,
/// pinch or double-tap to zoom, see details, share, or send the photo
/// straight into one of the image tools.
class ImageViewerScreen extends ConsumerStatefulWidget {
  const ImageViewerScreen({super.key, required this.paths});

  final List<String> paths;

  @override
  ConsumerState<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends ConsumerState<ImageViewerScreen> {
  final _pages = PageController();
  int _index = 0;
  bool _zoomed = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  String get _current => widget.paths[_index];

  Future<void> _share() async {
    try {
      await Share.shareXFiles([XFile(_current)]);
    } catch (e) {
      debugPrint('Share failed: $e');
    }
  }

  void _showInfo() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => _InfoSheet(path: _current),
    );
  }

  void _openTool(ToolDefinition tool) {
    final paths = tool.acceptsMultiple ? widget.paths : [_current];
    openTool(context, ref, tool, input: ToolInput(paths: paths, kind: InputKind.image));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final paths = widget.paths;
    if (paths.isEmpty) {
      return ToolScaffold(
        title: l.imageViewerTitle,
        accentColor: _accent,
        body: EmptyState(icon: Icons.image_not_supported_rounded, message: l.imageViewerEmpty),
      );
    }
    final tools = [for (final id in _imageToolIds) ?ToolRegistry.byId(id)];
    final theme = Theme.of(context);
    final name = displayFileName(_current);

    return ToolScaffold(
      title: name.isEmpty ? l.imageViewerTitle : name,
      accentColor: _accent,
      actions: [
        IconButton(
          tooltip: l.imageViewerDetails,
          icon: const Icon(Icons.info_outline_rounded),
          onPressed: _showInfo,
        ),
        IconButton(
          tooltip: l.commonShare,
          icon: const Icon(Icons.share_rounded),
          onPressed: _share,
        ),
      ],
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: PageView.builder(
                    controller: _pages,
                    physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
                    itemCount: paths.length,
                    onPageChanged: (i) => setState(() {
                      _index = i;
                      _zoomed = false;
                    }),
                    itemBuilder: (context, i) => _ZoomableImage(
                      key: ValueKey(paths[i]),
                      path: paths[i],
                      semanticLabel: displayFileName(paths[i]),
                      onZoomChanged: (z) {
                        if (z != _zoomed && i == _index) setState(() => _zoomed = z);
                      },
                    ),
                  ),
                ),
                if (paths.length > 1)
                  PositionedDirectional(
                    start: 0,
                    end: 0,
                    bottom: 10,
                    child: Center(
                      child: Semantics(
                        liveRegion: true,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xCC202230),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            l.imageViewerOf(_index + 1, paths.length),
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (tools.isNotEmpty)
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surface.withValues(alpha: 0.94),
                border: Border(top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4))),
              ),
              padding: const EdgeInsets.only(top: 10, bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 8),
                    child: Text(
                      l.imageViewerDoMore,
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                  SizedBox(
                    height: 52 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6),
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: tools.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, i) => _ToolChip(tool: tools[i], onTap: () => _openTool(tools[i])),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ToolChip extends StatelessWidget {
  const _ToolChip({required this.tool, required this.onTap});

  final ToolDefinition tool;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Material(
      color: tool.accent.withValues(alpha: isDark ? 0.16 : 0.09),
      shape: StadiumBorder(side: BorderSide(color: tool.accent.withValues(alpha: 0.35))),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 14, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ToolIcon(icon: tool.icon, colors: tool.colors, size: 30),
              const SizedBox(width: 8),
              Text(
                tool.title(l),
                style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One photo with pinch zoom and double-tap zoom. Decoded at most 2560 px
/// on the long side so huge camera photos don't exhaust memory.
class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({super.key, required this.path, required this.semanticLabel, required this.onZoomChanged});

  final String path;
  final String semanticLabel;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage> with SingleTickerProviderStateMixin {
  final _tc = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  )..addListener(() {
      final tween = _tween;
      if (tween != null) _tc.value = tween.transform(Curves.easeOutCubic.transform(_anim.value));
    });
  Matrix4Tween? _tween;
  Offset? _tapAt;
  bool _zoomed = false;

  late final ImageProvider _image = ResizeImage(
    FileImage(File(widget.path)),
    width: 2560,
    height: 2560,
    policy: ResizeImagePolicy.fit,
  );

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _onTransform() {
    final zoomed = _tc.value.getMaxScaleOnAxis() > 1.02;
    if (zoomed != _zoomed) {
      _zoomed = zoomed;
      widget.onZoomChanged(zoomed);
    }
  }

  void _toggleZoom(Size size) {
    final s = _tc.value.getMaxScaleOnAxis();
    final Matrix4 target;
    if (s > 1.02) {
      target = Matrix4.identity();
    } else {
      const n = 2.5;
      final at = _tapAt ?? size.center(Offset.zero);
      final tx = (at.dx - at.dx * n).clamp(size.width - size.width * n, 0.0);
      final ty = (at.dy - at.dy * n).clamp(size.height - size.height * n, 0.0);
      target = Matrix4(n, 0, 0, 0, 0, n, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);
    }
    _tween = Matrix4Tween(begin: _tc.value.clone(), end: target);
    _anim
      ..reset()
      ..forward();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (context, c) => GestureDetector(
        onDoubleTapDown: (d) => _tapAt = d.localPosition,
        onDoubleTap: () => _toggleZoom(c.biggest),
        child: InteractiveViewer(
          transformationController: _tc,
          minScale: 1,
          maxScale: 6,
          onInteractionStart: (_) => _anim.stop(),
          child: SizedBox.expand(
            child: Image(
              image: _image,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              semanticLabel: widget.semanticLabel,
              filterQuality: FilterQuality.medium,
              frameBuilder: (context, child, frame, sync) => sync || frame != null
                  ? child
                  : const Center(child: CircularProgressIndicator(color: _accent)),
              errorBuilder: (context, _, _) => EmptyState(
                icon: Icons.broken_image_outlined,
                message: l.imageViewerOpenFailed,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoSheet extends StatefulWidget {
  const _InfoSheet({required this.path});

  final String path;

  @override
  State<_InfoSheet> createState() => _InfoSheetState();
}

class _InfoSheetState extends State<_InfoSheet> {
  late final Future<({int bytes, int? width, int? height})> _info = _load();

  String get path => widget.path;

  Future<({int bytes, int? width, int? height})> _load() async {
    var bytes = 0;
    int? width, height;
    try {
      bytes = await File(path).length();
    } catch (_) {}
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      width = descriptor.width;
      height = descriptor.height;
      descriptor.dispose();
      buffer.dispose();
    } catch (_) {}
    return (bytes: bytes, width: width, height: height);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(24, 0, 24, 20),
        child: FutureBuilder(
          future: _info,
          builder: (context, snap) {
            final info = snap.data;
            Widget row(IconData icon, String label, String value) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: _accent, size: 22),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                        const SizedBox(height: 2),
                        SelectableText(value, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
              ),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.imageViewerDetails, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                row(Icons.image_outlined, l.imageViewerName, displayFileName(path)),
                if (info == null)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator(color: _accent)),
                  )
                else ...[
                  row(Icons.sd_storage_outlined, l.imageViewerSize, FileUtils.formatFileSize(info.bytes)),
                  if (info.width != null && info.height != null)
                    row(
                      Icons.aspect_ratio_rounded,
                      l.imageViewerDimensions,
                      '${info.width} × ${info.height} px',
                    ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
