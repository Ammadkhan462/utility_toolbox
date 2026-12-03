import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/doc_scanner/doc_scanner_screen.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  ThemeMode mode = ThemeMode.light,
}) async {
  // Searchable text off: no OCR platform calls in tests.
  SharedPreferences.setMockInitialValues({'doc_scan_options_v1': 'pdf|a4|standard|0'});
  final storage = StorageService(await SharedPreferences.getInstance());
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: locale,
        themeMode: mode,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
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
  await tester.pump(const Duration(milliseconds: 50));
}

Finder _list() => find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first;

void main() {
  testWidgets('intro explains the scanner and reports it is Android-only here', (tester) async {
    await _pump(tester, const DocScannerScreen());
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.docScanHeadline), findsOneWidget);
    expect(find.text(l.docScanStart), findsOneWidget);
    expect(find.text(l.docScanAndroidOnly), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review shows pages, output options and hand-offs', (tester) async {
    await _pump(tester, const DocScannerScreen(debugPagePaths: ['/nope/a.jpg', '/nope/b.jpg', '/nope/c.jpg']));
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.docScanPageCount(3)), findsOneWidget);
    expect(find.text(l.docScanAddPages), findsWidgets);
    expect(find.text(l.docScanSavePdf), findsOneWidget);

    await tester.scrollUntilVisible(find.text(l.docScanNextSteps), 200, scrollable: _list());
    expect(find.text(l.docScanPageSizeLabel), findsOneWidget);
    expect(find.text(l.docScanActionSign), findsOneWidget);

    // JPG output hides the PDF-only options.
    await tester.scrollUntilVisible(find.text(l.docScanFormatJpg), -200, scrollable: _list());
    await tester.tap(find.text(l.docScanFormatJpg));
    await tester.pump();
    expect(find.text(l.docScanPageSizeLabel), findsNothing);
    expect(find.text(l.docScanSaveImages), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('page sheet offers rotate, retake and delete with undo', (tester) async {
    await _pump(tester, const DocScannerScreen(debugPagePaths: ['/nope/a.jpg', '/nope/b.jpg']));
    final l = lookupAppLocalizations(const Locale('en'));
    final semantics = tester.ensureSemantics();
    await tester.tap(find.bySemanticsLabel(l.docScanPageOf(1, 2)));
    await tester.pumpAndSettle();
    expect(find.text(l.docScanRotateLeft), findsOneWidget);
    expect(find.text(l.docScanRetake), findsOneWidget);
    await tester.tap(find.text(l.docScanDeletePage));
    await tester.pumpAndSettle();
    expect(find.text(l.docScanPageCount(1)), findsOneWidget);
    await tester.tap(find.text(l.commonUndo));
    await tester.pumpAndSettle();
    expect(find.text(l.docScanPageCount(2)), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('RTL, dark mode and large text lay out without errors', (tester) async {
    await _pump(
      tester,
      const DocScannerScreen(debugPagePaths: ['/nope/a.jpg', '/nope/b.jpg']),
      locale: const Locale('ur'),
      textScale: 2,
      mode: ThemeMode.dark,
    );
    final l = lookupAppLocalizations(const Locale('ur'));
    await tester.scrollUntilVisible(find.text(l.docScanNextSteps), 300, scrollable: _list());
    expect(tester.takeException(), isNull);
  });
}
