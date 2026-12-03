import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/core/theme/app_theme.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_geometry.dart';
import 'package:utility_toolbox/features/passport_photo/passport_photo_screen.dart';
import 'package:utility_toolbox/features/passport_photo/widgets/passport_frame_view.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> _pump(
  WidgetTester tester, {
  Widget home = const PassportPhotoScreen(),
  Locale locale = const Locale('en'),
  double textScale = 1,
  ThemeMode mode = ThemeMode.light,
  Map<String, Object> prefs = const {},
  bool settle = true,
  // The app theme uses google_fonts, which tries the network when a test
  // runs real async work; flows that need runAsync use a plain theme.
  bool appTheme = true,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final storage = StorageService(await SharedPreferences.getInstance());
  tester.view.physicalSize = const Size(360 * 2, 740 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: locale,
        theme: appTheme ? AppTheme.lightTheme : ThemeData.light(),
        darkTheme: appTheme ? AppTheme.darkTheme : ThemeData.dark(),
        themeMode: mode,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

/// Lets real isolates/decoders run, then settles (with a short timeout so a
/// spinner can never hang the test).
Future<void> _work(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle(
    const Duration(milliseconds: 100),
    EnginePhase.sendSemanticsUpdate,
    const Duration(seconds: 5),
  );
}

void main() {
  testWidgets('size step: list, search, custom size', (tester) async {
    await _pump(tester);
    expect(find.text('Choose a photo size'), findsOneWidget);
    expect(find.text('Pakistan'), findsOneWidget);
    expect(find.textContaining('Check the latest official requirements'), findsNothing); // below the fold

    await tester.enterText(find.byType(TextField), '2x2');
    await tester.pumpAndSettle();
    expect(find.text('United States'), findsOneWidget);
    expect(find.text('Pakistan'), findsNothing);

    await tester.enterText(find.byType(TextField), 'zzzz');
    await tester.pumpAndSettle();
    expect(find.text('No sizes match your search.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'custom');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom size'));
    await tester.pumpAndSettle();
    expect(find.text('Use this size'), findsOneWidget);
    await tester.tap(find.text('Pixels'));
    await tester.pumpAndSettle();
    // 35 × 45 mm → 413 × 531 px.
    expect(find.text('413'), findsOneWidget);
    expect(find.text('531'), findsOneWidget);
    await tester.tap(find.text('Use this size'));
    await tester.pumpAndSettle();

    // Moves on to the photo step and remembers the choice.
    expect(find.text('Add your photo'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('passport_photo_last_preset_v1'), 'custom:px:413:531');
  });

  testWidgets('remembers the last preset; back returns to sizes', (tester) async {
    await _pump(tester, prefs: {'passport_photo_last_preset_v1': 'us_passport'});
    expect(find.text('Last used'), findsOneWidget);
    expect(find.text('United States'), findsWidgets);
    await tester.tap(find.text('United States').first);
    await tester.pumpAndSettle();
    expect(find.text('Add your photo'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    // System back goes to the previous step, not out of the tool.
    final dynamic state = tester.state(find.byType(Navigator));
    await state.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Choose a photo size'), findsOneWidget);
  });

  for (final (name, locale, scale, mode) in [
    ('Arabic RTL dark', const Locale('ar'), 1.0, ThemeMode.dark),
    ('Urdu large text', const Locale('ur'), 2.0, ThemeMode.light),
    ('Hindi', const Locale('hi'), 1.3, ThemeMode.dark),
    ('Indonesian', const Locale('id'), 1.0, ThemeMode.light),
  ]) {
    testWidgets('renders without overflow: $name', (tester) async {
      await _pump(tester, locale: locale, textScale: scale, mode: mode);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(InkWell).at(3)); // a preset tile
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  for (final (name, locale, scale, mode) in [
    ('English', const Locale('en'), 1.0, ThemeMode.light),
    ('Urdu RTL large text dark', const Locale('ur'), 2.0, ThemeMode.dark),
  ]) {
    testWidgets('full flow with a photo: $name', (tester) async {
      final dir = Directory.systemTemp.createTempSync('pp_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final photo = File('${dir.path}/face.jpg');
      final im = img.Image(width: 600, height: 800);
      img.fill(im, color: img.ColorRgb8(200, 210, 220));
      img.fillCircle(im, x: 300, y: 300, radius: 120, color: img.ColorRgb8(180, 130, 100));
      photo.writeAsBytesSync(img.encodeJpg(im));

      await _pump(
        tester,
        home: PassportPhotoScreen(initialPath: photo.path),
        locale: locale,
        textScale: scale,
        mode: mode,
        prefs: {'passport_photo_last_preset_v1': 'pk_passport'},
        settle: false,
        appTheme: false,
      );
      await _work(tester);
      expect(tester.takeException(), isNull);

      // Size → pick the remembered preset.
      final pakistan = find.text(locale.languageCode == 'en' ? 'Pakistan' : 'پاکستان');
      final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.byType(TextField), 150, scrollable: list);
      await tester.enterText(find.byType(TextField), 'cnic');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(pakistan, 150, scrollable: list);
      await tester.tap(pakistan);
      await _work(tester);
      expect(find.byType(PassportFrameView), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Align → Background (segmentation is unavailable in tests).
      await tester.ensureVisible(find.byIcon(Icons.arrow_forward_rounded));
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await _work(tester);
      expect(find.byType(PassportFrameView), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Background → Save renders the real photo.
      await tester.ensureVisible(find.byIcon(Icons.arrow_forward_rounded));
      await tester.tap(find.byIcon(Icons.arrow_forward_rounded));
      await _work(tester);
      expect(tester.takeException(), isNull);
      if (locale.languageCode == 'en') {
        expect(find.text('413 × 531 px'), findsOneWidget);
        expect(find.text('300 DPI'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('8 photos fit'), 200);
        await tester.tap(find.text('A4'));
        await tester.pumpAndSettle();
        expect(find.text('30 photos fit'), findsOneWidget);
        await tester.tap(find.byTooltip('Fewer copies'));
        await tester.pumpAndSettle();
        expect(find.text('29'), findsOneWidget);
      } else {
        expect(find.text('413 × 531 پکسل'), findsOneWidget);
      }
      // Build the whole save page (print sheet card too) and check layout.
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('frame view draws guides and drags the photo', (tester) async {
    final image = await tester.runAsync(() => _testImage(300, 400));
    final transform = ValueNotifier(EditTransform.identity);
    EditTransform? changed;
    const spec = PhotoSpec(widthMm: 35, heightMm: 45, headMinMm: 32, headMaxMm: 36);
    await _pump(
      tester,
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 500,
          child: PassportFrameView(
            spec: spec,
            sourceW: 1500,
            sourceH: 2000,
            original: image!,
            transform: transform,
            showGuides: true,
            showOutside: true,
            interactive: true,
            guideTopLabel: 'Top of head',
            guideChinLabel: 'Chin',
            semanticLabel: 'Photo position',
            onChanged: (t) {
              changed = t;
              transform.value = t;
            },
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(PassportFrameView), const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(changed, isNotNull);
    expect(changed!.dx, greaterThan(0));
    expect(changed!.scale, closeTo(1, 1e-9));
    expect(find.bySemanticsLabel('Photo position'), findsOneWidget);
    image.dispose();
  });
}

Future<ui.Image> _testImage(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF8899AA));
  return recorder.endRecording().toImage(w, h);
}
