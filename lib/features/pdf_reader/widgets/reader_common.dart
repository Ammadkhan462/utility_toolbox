import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:utility_toolbox/core/routing/app_routes.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// The reader's colours (same pair as its tool icon).
const readerAccent = Color(0xFFFF5C7A);
const readerGradientColors = [Color(0xFFFF5C7A), Color(0xFFFF8CA0)];
const readerGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: readerGradientColors,
);

/// System picker for one PDF. Null when cancelled or unavailable.
Future<String?> pickPdfForReader() async {
  try {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    return result?.files.single.path;
  } on PlatformException catch (e) {
    debugPrint('PDF pick failed: $e');
    return null;
  }
}

/// Opens [path] in a reading screen on top of the current one.
Future<void> openInReader(BuildContext context, String path) =>
    context.push(AppRoutes.pdfReader, extra: ToolInput(paths: [path], kind: InputKind.pdf));

/// Swaps the current reading screen for one showing [path].
void replaceInReader(BuildContext context, String path) =>
    context.pushReplacement(AppRoutes.pdfReader, extra: ToolInput(paths: [path], kind: InputKind.pdf));

/// "2 h ago", "Yesterday", "12 Mar 2026".
String openedAgoLabel(AppLocalizations l, BuildContext context, DateTime then) {
  final (unit, n) = timeAgo(then, DateTime.now());
  return switch (unit) {
    AgoUnit.justNow => l.readerAgoJustNow,
    AgoUnit.minutes => l.readerAgoMinutes(n),
    AgoUnit.hours => l.readerAgoHours(n),
    AgoUnit.yesterday => l.readerAgoYesterday,
    AgoUnit.days => l.readerAgoDays(n),
    AgoUnit.date => DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(then),
  };
}

/// First-page thumbnail of a library document, or a tidy placeholder.
class ReaderDocThumb extends StatelessWidget {
  const ReaderDocThumb({
    super.key,
    required this.thumbPath,
    required this.locked,
    this.width = 52,
  });

  final String? thumbPath;
  final bool locked;
  final double width;

  @override
  Widget build(BuildContext context) {
    final height = width * 1.38;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            readerAccent.withValues(alpha: 0.16),
            readerAccent.withValues(alpha: 0.06),
          ],
        ),
      ),
      child: Center(
        child: Icon(
          locked ? Icons.lock_rounded : Icons.picture_as_pdf_rounded,
          color: readerAccent,
          size: width * 0.46,
        ),
      ),
    );
    final path = thumbPath;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2))],
      ),
      clipBehavior: Clip.antiAlias,
      child: path == null
          ? placeholder
          : Image.file(
              File(path),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              cacheWidth: (width * dpr).round(),
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => placeholder,
            ),
    );
  }
}
