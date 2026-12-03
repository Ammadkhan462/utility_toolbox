import 'package:flutter/material.dart';
import 'package:utility_toolbox/features/pdf_reader/widgets/reader_library_home.dart';
import 'package:utility_toolbox/features/pdf_reader/widgets/reader_session.dart';

/// PDF Reader. Without a file it shows the library (Open PDF + recently
/// read documents); with one — from "Open with", the share sheet, another
/// tool or the library — it opens it for reading.
class PdfReaderScreen extends StatelessWidget {
  const PdfReaderScreen({super.key, this.initialPath});

  final String? initialPath;

  @override
  Widget build(BuildContext context) {
    final path = initialPath;
    if (path == null || path.isEmpty) return const ReaderLibraryHome();
    return ReaderSession(key: ValueKey(path), path: path);
  }
}
