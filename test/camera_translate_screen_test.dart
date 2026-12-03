import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/core/theme/app_theme.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_screen.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

Future<void> _pump(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  ThemeMode mode = ThemeMode.light,
  Map<String, Object> prefs = const {},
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
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: mode,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const CameraTranslateScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('start screen: defaults to Detect language → app language', (tester) async {
    await _pump(tester);
    expect(find.text('Translate any photo'), findsOneWidget);
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Choose photo'), findsOneWidget);
    expect(find.text('Detect language'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    // Swap is disabled while the source is "Detect language".
    final swap = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.swap_horiz_rounded));
    expect(swap.onPressed, isNull);
  });

  testWidgets('remembers languages, swaps, and the source list only has readable languages', (tester) async {
    await _pump(tester, prefs: {'camera_translate_source': 'es', 'camera_translate_target': 'ur'});
    expect(find.text('Spanish'), findsOneWidget);
    expect(find.text('Urdu'), findsOneWidget);
    // Urdu can't be read from photos, so it can't become the source.
    final swap = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.swap_horiz_rounded));
    expect(swap.onPressed, isNull);

    await tester.tap(find.text('Spanish'));
    await tester.pumpAndSettle();
    expect(find.text('Detect language'), findsOneWidget); // first row of the sheet
    await tester.enterText(find.byType(TextField), 'urd');
    await tester.pumpAndSettle();
    expect(find.text('No languages found'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hin');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hindi'));
    await tester.pumpAndSettle();
    expect(find.text('Hindi'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('camera_translate_source'), 'hi');
    expect(prefs.getString('camera_translate_target'), 'ur');
  });

  for (final (locale, scale, mode) in [
    (const Locale('ur'), 2.0, ThemeMode.dark),
    (const Locale('ar'), 1.3, ThemeMode.light),
    (const Locale('bn'), 1.6, ThemeMode.dark),
  ]) {
    testWidgets('lays out without overflow ($locale ×$scale, $mode)', (tester) async {
      await _pump(tester, locale: locale, textScale: scale, mode: mode);
      expect(tester.takeException(), isNull);
      expect(find.byType(CameraTranslateScreen), findsOneWidget);
      await tester.drag(find.byType(ListView).first, const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
