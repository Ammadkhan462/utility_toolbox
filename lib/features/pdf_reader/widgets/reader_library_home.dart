import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:utility_toolbox/core/utils/file_utils.dart';
import 'package:utility_toolbox/core/widgets/feature_badge.dart';
import 'package:utility_toolbox/core/widgets/glass_card.dart';
import 'package:utility_toolbox/core/widgets/gradient_icon_badge.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/section_header.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_library.dart';
import 'package:utility_toolbox/features/pdf_reader/widgets/reader_common.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// The reader's home: a big "Open PDF" button and the documents read
/// recently, newest first, each with its thumbnail and reading progress.
class ReaderLibraryHome extends ConsumerWidget {
  const ReaderLibraryHome({super.key});

  Future<void> _pick(BuildContext context) async {
    final path = await pickPdfForReader();
    if (path != null && context.mounted) await openInReader(context, path);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final entries = ref.watch(readerLibraryProvider);
    final library = ref.read(readerLibraryProvider.notifier);

    final slivers = <Widget>[
      SliverToBoxAdapter(child: _Hero(onOpen: () => _pick(context))),
    ];
    if (entries == null) {
      slivers.add(
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator(color: readerAccent)),
          ),
        ),
      );
    } else if (entries.isEmpty) {
      slivers.add(const SliverToBoxAdapter(child: _EmptyLibrary()));
    } else {
      final first = entries.first;
      slivers
        ..add(SliverToBoxAdapter(child: SectionHeader(title: l.readerContinueReading)))
        ..add(
          SliverToBoxAdapter(
            child: _RemovableDoc(
              entry: first,
              child: _ContinueCard(
                entry: first,
                thumbPath: library.thumbPathOf(first),
                onOpen: () => _openEntry(context, library, first),
              ),
            ),
          ),
        );
      if (entries.length > 1) {
        slivers
          ..add(SliverToBoxAdapter(child: SectionHeader(title: l.readerRecent)))
          ..add(
            SliverList.builder(
              itemCount: entries.length - 1,
              itemBuilder: (context, i) {
                final e = entries[i + 1];
                return _RemovableDoc(
                  key: ValueKey(e.id),
                  entry: e,
                  child: _DocRow(
                    entry: e,
                    thumbPath: library.thumbPathOf(e),
                    onOpen: () => _openEntry(context, library, e),
                  ),
                );
              },
            ),
          );
      }
      slivers.add(const SliverToBoxAdapter(child: _DefaultReaderTip()));
    }
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 24)));

    return ToolScaffold(
      title: l.toolPdfReaderTitle,
      accentColor: readerAccent,
      body: CustomScrollView(slivers: slivers),
    );
  }

  static void _openEntry(BuildContext context, ReaderLibrary library, LibraryEntry e) {
    final path = library.pathOf(e);
    if (path != null) openInReader(context, path);
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 0),
      child: GlassCard(
        accentColor: readerAccent,
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const GradientIconBadge(
                  icon: Icons.chrome_reader_mode_rounded,
                  gradient: readerGradient,
                  size: 48,
                  iconSize: 24,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.readerHeroTitle,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l.readerHeroBody,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FeatureBadge(icon: Icons.search_rounded, label: l.readerBadgeSearch, accent: readerAccent),
                FeatureBadge(icon: Icons.dark_mode_rounded, label: l.readerBadgeNight, accent: readerAccent),
                FeatureBadge(icon: Icons.record_voice_over_rounded, label: l.readerBadgeListen, accent: readerAccent),
                FeatureBadge(icon: Icons.wifi_off_rounded, label: l.readerBadgeOffline, accent: readerAccent),
              ],
            ),
            const SizedBox(height: 18),
            PremiumButton(
              label: l.readerOpenPdf,
              icon: Icons.folder_open_rounded,
              gradient: readerGradient,
              onPressed: onOpen,
            ),
          ],
        ),
      ),
    );
  }
}

/// Swipe (or the ⋮ menu) removes a document, with Undo.
class _RemovableDoc extends ConsumerWidget {
  const _RemovableDoc({super.key, required this.entry, required this.child});

  final LibraryEntry entry;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Dismissible(
      key: ValueKey('dismiss_${entry.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        margin: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 6),
        padding: const EdgeInsetsDirectional.only(end: 24),
        alignment: AlignmentDirectional.centerEnd,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.error,
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
      ),
      onDismissed: (_) => removeFromLibrary(context, ref, entry),
      child: child,
    );
  }
}

void removeFromLibrary(BuildContext context, WidgetRef ref, LibraryEntry entry) {
  final l = AppLocalizations.of(context);
  final library = ref.read(readerLibraryProvider.notifier);
  library.hide(entry.id);
  final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
  messenger
      .showSnackBar(
        SnackBar(
          content: Text(l.readerRemoved),
          action: SnackBarAction(label: l.commonUndo, onPressed: () => library.restore(entry)),
        ),
      )
      .closed
      .then((reason) {
        if (reason != SnackBarClosedReason.action) library.purge(entry.id);
      });
}

Future<void> _shareEntry(ReaderLibrary library, LibraryEntry e) async {
  final path = library.pathOf(e);
  if (path == null) return;
  await Share.shareXFiles([XFile(path, mimeType: 'application/pdf')]);
}

class _DocMenu extends ConsumerWidget {
  const _DocMenu({required this.entry});

  final LibraryEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    return PopupMenuButton<int>(
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (v) {
        final library = ref.read(readerLibraryProvider.notifier);
        if (v == 0) _shareEntry(library, entry);
        if (v == 1) removeFromLibrary(context, ref, entry);
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 0,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.share_rounded),
            title: Text(l.commonShare),
          ),
        ),
        PopupMenuItem(
          value: 1,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.playlist_remove_rounded),
            title: Text(l.readerRemove),
          ),
        ),
      ],
    );
  }
}

String _metaLine(AppLocalizations l, BuildContext context, LibraryEntry e) => [
  if (e.pageCount > 0) l.readerPages(e.pageCount),
  FileUtils.formatFileSize(e.sizeBytes),
  openedAgoLabel(l, context, e.openedAt),
].join(' · ');

String _titleOf(AppLocalizations l, LibraryEntry e) => e.title.isEmpty ? l.toolPdfReaderTitle : e.title;

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.entry, required this.thumbPath, required this.onOpen});

  final LibraryEntry entry;
  final String? thumbPath;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final e = entry;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 6),
      child: GlassCard(
        accentColor: readerAccent,
        padding: EdgeInsets.zero,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 4, 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ReaderDocThumb(thumbPath: thumbPath, locked: e.locked, width: 76),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _titleOf(l, e),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _metaLine(l, context, e),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        if (e.pageCount > 0) ...[
                          const SizedBox(height: 12),
                          _Progress(entry: e),
                        ],
                        const SizedBox(height: 12),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: PremiumButton(
                            label: l.readerContinue,
                            icon: Icons.menu_book_rounded,
                            gradient: readerGradient,
                            expanded: false,
                            dense: true,
                            onPressed: onOpen,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _DocMenu(entry: e),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.entry});

  final LibraryEntry entry;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final label = l.readerPageOf(entry.lastPage + 1, entry.pageCount);
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: entry.progress,
              minHeight: 5,
              color: readerAccent,
              backgroundColor: readerAccent.withValues(alpha: 0.15),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _DocRow extends StatelessWidget {
  const _DocRow({required this.entry, required this.thumbPath, required this.onOpen});

  final LibraryEntry entry;
  final String? thumbPath;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final e = entry;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 5),
      child: FrostPanel(
        accentColor: readerAccent,
        padding: EdgeInsets.zero,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 0, 10),
                child: Row(
                  children: [
                    ReaderDocThumb(thumbPath: thumbPath, locked: e.locked, width: 44),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _titleOf(l, e),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _metaLine(l, context, e),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                          if (e.pageCount > 1) ...[
                            const SizedBox(height: 8),
                            _Progress(entry: e),
                          ],
                        ],
                      ),
                    ),
                    _DocMenu(entry: e),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(24, 32, 24, 0),
      child: Column(
        children: [
          Icon(Icons.auto_stories_rounded, size: 56, color: readerAccent.withValues(alpha: 0.8)),
          const SizedBox(height: 14),
          Text(
            l.readerEmptyTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            l.readerEmptyBody,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 8),
          const _DefaultReaderTip(padding: EdgeInsets.only(top: 16)),
        ],
      ),
    );
  }
}

/// Teaches the one thing that makes the reader a daily habit: choosing the
/// app (and "Always") when opening a PDF from another app.
class _DefaultReaderTip extends StatelessWidget {
  const _DefaultReaderTip({this.padding = const EdgeInsetsDirectional.fromSTEB(16, 20, 16, 0)});

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: padding,
      child: FrostPanel(
        accentColor: readerAccent,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: readerAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.lightbulb_outline_rounded, color: readerAccent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.readerTipTitle,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l.readerTipBody,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
