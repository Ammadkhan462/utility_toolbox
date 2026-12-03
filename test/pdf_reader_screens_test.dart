import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/pdf_reader/image_viewer_screen.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';
import 'package:utility_toolbox/features/pdf_reader/pdf_reader_screen.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_library.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> pumpScreen(
  WidgetTester tester,
  Widget screen, {
  List<LibraryEntry> entries = const [],
  Locale locale = const Locale('en'),
  double textScale = 1,
}) async {
  // A phone-sized screen.
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  // No native PDF renderer in tests: pages just stay as loading paper.
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('net.nfet.printing'),
    (call) async => null,
  );
  SharedPreferences.setMockInitialValues({'remove_ads_purchased': true});
  final storage = StorageService(await SharedPreferences.getInstance());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        readerLibraryProvider.overrideWith((ref) => ReaderLibrary.withEntries(entries)),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: screen,
      ),
    ),
  );
  await tester.pump();
}

LibraryEntry doc(String id, String title, {int minutesAgo = 0, int pages = 10, int page = 2}) => LibraryEntry(
  id: id,
  title: title,
  relativePath: '$id/$title.pdf',
  sizeBytes: 2 * 1024 * 1024,
  fingerprint: id,
  addedAt: DateTime.now().subtract(const Duration(days: 3)),
  openedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)),
  pageCount: pages,
  lastPage: page,
);

Future<String> writePdf({String? password, int pages = 3}) async {
  final d = sf.PdfDocument();
  final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 18);
  for (var i = 0; i < pages; i++) {
    d.pages.add().graphics.drawString('Page ${i + 1}', font, bounds: const Rect.fromLTWH(20, 20, 300, 40));
  }
  if (password != null) {
    d.security.userPassword = password;
    d.security.ownerPassword = password;
  }
  final bytes = Uint8List.fromList(await d.save());
  d.dispose();
  final dir = await Directory.systemTemp.createTemp('reader_test_');
  final file = File('${dir.path}/Test.pdf');
  await file.writeAsBytes(bytes);
  return file.path;
}

/// Lets the reader's isolates and file I/O finish, then settles frames.
Future<void> settleIo(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  group('library home', () {
    testWidgets('empty library explains how to open PDFs', (tester) async {
      await pumpScreen(tester, const PdfReaderScreen());
      expect(find.text('PDF Reader'), findsWidgets);
      expect(find.text('Open PDF'), findsOneWidget);
      expect(find.text('No PDFs yet'), findsOneWidget);
      expect(find.text('Open PDFs straight from WhatsApp'), findsOneWidget);
    });

    testWidgets('shows continue reading and recent documents with progress', (tester) async {
      await pumpScreen(
        tester,
        const PdfReaderScreen(),
        entries: [doc('a', 'Invoice March'), doc('b', 'Class notes', minutesAgo: 120, page: 0)],
      );
      expect(find.text('Continue reading'), findsOneWidget);
      expect(find.text('Invoice March'), findsOneWidget);
      expect(find.text('Page 3 of 10'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Class notes'), 200);
      expect(find.text('Recent'), findsOneWidget);
      expect(find.text('Page 1 of 10'), findsOneWidget);
    });

    testWidgets('swipe removes a document with undo', (tester) async {
      await pumpScreen(
        tester,
        const PdfReaderScreen(),
        entries: [doc('a', 'Invoice March'), doc('b', 'Class notes', minutesAgo: 5)],
      );
      await tester.scrollUntilVisible(find.text('Class notes'), 200);
      await tester.pumpAndSettle();
      await tester.drag(find.text('Class notes'), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('Class notes'), findsNothing);
      expect(find.text('Removed from list'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Class notes'), findsOneWidget);
    });

    testWidgets('RTL Urdu with large text lays out without overflow', (tester) async {
      await pumpScreen(
        tester,
        const PdfReaderScreen(),
        entries: [doc('a', 'رسید'), doc('b', 'نوٹس', minutesAgo: 3000)],
        locale: const Locale('ur'),
        textScale: 1.6,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('PDF کھولیں'), findsOneWidget);
    });
  });

  group('reading', () {
    testWidgets('opens a PDF and shows the page indicator and actions', (tester) async {
      final path = await tester.runAsync(() => writePdf(pages: 3));
      await pumpScreen(tester, PdfReaderScreen(initialPath: path));
      await settleIo(tester);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('Tools'), findsOneWidget);
      expect(find.text('Listen'), findsOneWidget);
      expect(find.byTooltip('Search'), findsOneWidget);
      expect(find.text('Test'), findsOneWidget); // title from file name
    });

    testWidgets('locked PDF asks for the password', (tester) async {
      final path = await tester.runAsync(() => writePdf(password: 'pw'));
      await pumpScreen(tester, PdfReaderScreen(initialPath: path));
      await settleIo(tester);
      expect(find.text('This PDF is locked'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'wrong');
      await tester.tap(find.text('Open'));
      await settleIo(tester);
      expect(find.text('That password isn’t right. Please try again.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'pw');
      await tester.tap(find.text('Open'));
      await settleIo(tester);
      expect(find.text('1 / 3'), findsOneWidget);
    });

    testWidgets('a file that is not a PDF shows a friendly error', (tester) async {
      final path = await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('reader_test_');
        final f = File('${dir.path}/fake.pdf');
        await f.writeAsString('this is not a pdf at all');
        return f.path;
      });
      await pumpScreen(tester, PdfReaderScreen(initialPath: path));
      await settleIo(tester);
      expect(find.textContaining('can’t be opened'), findsOneWidget);
      expect(find.text('Open another PDF'), findsOneWidget);
    });
  });

  group('image viewer', () {
    testWidgets('no images shows an empty state', (tester) async {
      await pumpScreen(tester, const ImageViewerScreen(paths: []));
      expect(find.text('No image to show'), findsOneWidget);
    });

    testWidgets('shows name, counter and image tools', (tester) async {
      await pumpScreen(
        tester,
        const ImageViewerScreen(paths: ['/nope/1733200000000_0_IMG-1.jpg', '/nope/IMG-2.jpg']),
      );
      expect(find.text('IMG-1.jpg'), findsOneWidget);
      expect(find.text('1 of 2'), findsOneWidget);
      expect(find.text('Do more with this photo'), findsOneWidget);
      expect(find.byTooltip('Share'), findsOneWidget);
    });
  });
}
