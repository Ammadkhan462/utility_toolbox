import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/id_card_scan/id_card_scan_screen.dart';
import 'package:utility_toolbox/features/id_card_scan/logic/id_card_layout.dart';
import 'package:utility_toolbox/features/id_card_scan/services/id_card_pdf.dart';
import 'package:utility_toolbox/features/id_card_scan/widgets/id_card_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  ThemeMode mode = ThemeMode.light,
}) async {
  SharedPreferences.setMockInitialValues({});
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

Finder _list() => find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;

void main() {
  testWidgets('guided start: front side first, scanner error offers a photo instead', (tester) async {
    await _pump(tester, const IdCardScanScreen());
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.idCardIntroTitle), findsOneWidget);
    expect(find.text(l.idCardStepOf(1)), findsOneWidget);
    // Bottom CTA plus the pill inside the empty front slot.
    expect(find.text(l.idCardScanFront), findsWidgets);

    await tester.tap(find.text(l.idCardScanFront).last);
    await tester.pump();
    expect(find.text(l.docScanAndroidOnly), findsOneWidget);
    expect(find.text(l.idCardFromGallery), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('both sides captured: layout options, swap and actions', (tester) async {
    await _pump(tester, const IdCardScanScreen(debugSidePaths: ['/nope/front.jpg', '/nope/back.jpg']));
    final l = lookupAppLocalizations(const Locale('en'));
    final semantics = tester.ensureSemantics();
    expect(find.text(l.idCardSwap), findsOneWidget);
    await tester.scrollUntilVisible(find.text(l.idCardLayoutTitle), 200, scrollable: _list());
    expect(find.text(l.docScanSavePdf), findsOneWidget);
    expect(find.text(l.idCardPrint), findsOneWidget);
    await tester.scrollUntilVisible(find.byType(IdCardSheetPreview), 200, scrollable: _list());
    expect(find.bySemanticsLabel(l.idCardPreview), findsOneWidget);

    await tester.scrollUntilVisible(find.text(l.idCardFitWidth), 200, scrollable: _list());
    await tester.ensureVisible(find.text(l.idCardFitWidth));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.idCardFitWidth));
    await tester.pumpAndSettle();
    expect(find.text(l.idCardFitHint), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('RTL, dark mode and large text lay out without errors', (tester) async {
    await _pump(
      tester,
      const IdCardScanScreen(debugSidePaths: ['/nope/front.jpg']),
      locale: const Locale('ur'),
      textScale: 1.8,
      mode: ThemeMode.dark,
    );
    final l = lookupAppLocalizations(const Locale('ur'));
    expect(find.text(l.idCardScanBack), findsWidgets);
    await tester.scrollUntilVisible(find.text(l.idCardTipsTitle), 300, scrollable: _list());
    expect(tester.takeException(), isNull);
  });

  group('PDF', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('id_card_pdf_test_'));
    tearDown(() => dir.deleteSync(recursive: true));

    String jpeg(String name, int w, int h) {
      final path = '${dir.path}/$name.jpg';
      File(path).writeAsBytesSync(img.encodeJpg(img.Image(width: w, height: h)..clear(img.ColorRgb8(30, 90, 200))));
      return path;
    }

    test('two sides with captions on A4 and Letter', () async {
      final sides = [
        IdCardImage(path: jpeg('f', 856, 540), width: 856, height: 540),
        IdCardImage(path: jpeg('b', 856, 540), width: 856, height: 540),
      ];
      final label = IdCardLabelBitmap(rgba: Uint8List(40 * 10 * 4), width: 40, height: 10);
      for (final paper in [CardPaper.a4, CardPaper.letter]) {
        final out = await buildIdCardPdf(
          IdCardPdfJob(
            paper: paperFor(paper),
            mode: CardSizeMode.actual,
            sides: sides,
            labels: [label, label],
            outPath: '${dir.path}/${paper.name}.pdf',
            title: 'ID Card',
          ),
        );
        final doc = sf.PdfDocument(inputBytes: File(out).readAsBytesSync());
        expect(doc.pages.count, 1);
        final size = doc.pages[0].size;
        expect(size.width, closeTo(mmToPt(paperFor(paper).width), 0.5));
        expect(size.height, closeTo(mmToPt(paperFor(paper).height), 0.5));
        doc.dispose();
      }
    });

    test('front only, fit width', () async {
      final out = await buildIdCardPdf(
        IdCardPdfJob(
          paper: kA4Mm,
          mode: CardSizeMode.fitWidth,
          sides: [IdCardImage(path: jpeg('f', 540, 856), width: 540, height: 856)],
          outPath: '${dir.path}/single.pdf',
        ),
      );
      expect(File(out).lengthSync(), greaterThan(1000));
    });
  });
}
