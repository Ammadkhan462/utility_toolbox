import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/core/theme/app_theme.dart';
import 'package:utility_toolbox/features/compress_to_size/compress_to_size_screen.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> _pump(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  ThemeMode mode = ThemeMode.light,
  String? path,
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final storage = StorageService(await SharedPreferences.getInstance());
  tester.view.physicalSize = const Size(360 * 2, 740 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: locale,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: mode,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: CompressToSizeScreen(initialPath: path),
      ),
    ),
  );
  await tester.pump();
}

/// Lets real async work (file I/O, isolates) run until [done] shows up.
Future<void> _waitFor(WidgetTester tester, Finder done) async {
  for (var i = 0; i < 200 && done.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 300));
  expect(done, findsWidgets);
}

void main() {
  testWidgets('start screen in English', (tester) async {
    await _pump(tester);
    expect(find.text('Make it small enough to upload'), findsOneWidget);
    expect(find.text('Choose photos'), findsOneWidget);
    expect(find.text('Choose a PDF or file'), findsOneWidget);
  });

  testWidgets('start screen: Urdu (RTL), dark, large text — no overflow', (tester) async {
    await _pump(tester, locale: const Locale('ur'), mode: ThemeMode.dark, textScale: 1.6);
    expect(find.text('تصاویر منتخب کریں'), findsOneWidget);
    expect(Directionality.of(tester.element(find.text('تصاویر منتخب کریں'))), TextDirection.rtl);
  });

  testWidgets('photo → IBPS preset → result inside 20–50 KB', (tester) async {
    late String path;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('cts_test_');
      addTearDown(() => dir.delete(recursive: true));
      final rnd = math.Random(3);
      final photo = img.Image(width: 900, height: 700);
      for (final p in photo) {
        final n = rnd.nextInt(40);
        p
          ..r = (p.x * 255 ~/ 900 + n).clamp(0, 255)
          ..g = (p.y * 255 ~/ 700 + n).clamp(0, 255)
          ..b = 120 + n;
      }
      path = '${dir.path}/exam photo.png';
      await File(path).writeAsBytes(img.encodePng(photo));
    });

    await _pump(tester, path: path);
    await _waitFor(tester, find.text('Target size'));
    expect(find.textContaining('900 × 700 px'), findsOneWidget);

    await tester.tap(find.text('Form presets'));
    await tester.pumpAndSettle();
    expect(find.text('Check the latest notice — rules change every exam cycle.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'ibps');
    await tester.pumpAndSettle();
    await tester.tap(find.text('IBPS · Photo'));
    await tester.pumpAndSettle();

    expect(find.text('200 × 230 px · 20–50 KB'), findsOneWidget);
    final compress = find.text('Compress to 20–50 KB');
    await tester.scrollUntilVisible(compress, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(compress);
    await _waitFor(tester, find.text('Within 20–50 KB'));
    expect(find.textContaining('900 × 700  →  200 × 230 px'), findsOneWidget);
    final save = find.text('Save to gallery');
    await tester.scrollUntilVisible(save, 200, scrollable: find.byType(Scrollable).first);
    expect(save, findsOneWidget);

    // Change size keeps the photo and goes back to the settings.
    final change = find.text('Change size');
    await tester.scrollUntilVisible(change, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(change);
    await tester.pumpAndSettle();
    expect(find.text('Target size'), findsOneWidget);
  });

  testWidgets('Urdu, dark, large text: signature preset with clean-up, no overflow', (tester) async {
    late String path;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('cts_test_');
      addTearDown(() => dir.delete(recursive: true));
      // Grey paper with a dark stroke, like a phone photo of a signature.
      final sig = img.Image(width: 1200, height: 500)..clear(img.ColorRgb8(176, 172, 168));
      img.drawLine(sig, x1: 100, y1: 300, x2: 1100, y2: 200, color: img.ColorRgb8(30, 30, 60), thickness: 14);
      path = '${dir.path}/sign.jpg';
      await File(path).writeAsBytes(img.encodeJpg(sig, quality: 92));
    });

    await _pump(tester, path: path, locale: const Locale('ur'), mode: ThemeMode.dark, textScale: 1.6);
    await _waitFor(tester, find.text('فارم کے تیار سائز'));
    await tester.tap(find.text('فارم کے تیار سائز').first);
    await tester.pumpAndSettle();
    final tile = find.text('IBPS · دستخط');
    await tester.scrollUntilVisible(tile, 150, scrollable: find.byType(Scrollable).last);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('دستخط صاف کریں'), findsOneWidget);

    final compress = find.text('10–20 KB تک کمپریس کریں');
    await tester.scrollUntilVisible(compress, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(compress);
    await _waitFor(tester, find.text('10–20 KB کے اندر'));
  });

  testWidgets('corrupt file shows a friendly error', (tester) async {
    late String path;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('cts_test_');
      addTearDown(() => dir.delete(recursive: true));
      path = '${dir.path}/broken.jpg';
      await File(path).writeAsBytes([0xFF, 0xD8, 0xFF, 1, 2, 3, 4, 5, 6]);
    });
    await _pump(tester, path: path);
    await _waitFor(tester, find.text('Choose another file'));
    expect(find.textContaining("couldn't be opened"), findsOneWidget);
  });
}
