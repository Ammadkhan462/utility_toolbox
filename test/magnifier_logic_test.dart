import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/magnifier/magnifier_logic.dart';
import 'package:utility_toolbox/features/magnifier/magnifier_screen.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

const white = Color(0xFFFFFFFF);
const black = Color(0xFF000000);
const midGrey = Color(0xFF808080);

void main() {
  group('filters', () {
    test('normal leaves colours alone', () {
      expect(filterMatrix(MagnifierFilter.normal), isNull);
      expect(applyFilter(MagnifierFilter.normal, const Color(0xFF123456)), const Color(0xFF123456));
    });

    test('every matrix is 5×4 and keeps alpha', () {
      for (final f in MagnifierFilter.values) {
        final m = filterMatrix(f);
        if (m == null) continue;
        expect(m.length, 20);
        expect(m.sublist(15), [0, 0, 0, 1, 0]);
        expect(applyFilter(f, const Color(0x80FFFFFF)).a, closeTo(0x80 / 255, 0.01));
      }
    });

    test('high contrast: grey, stretched to black and white', () {
      expect(applyFilter(MagnifierFilter.highContrast, white), white);
      expect(applyFilter(MagnifierFilter.highContrast, black), black);
      final grey = applyFilter(MagnifierFilter.highContrast, const Color(0xFF3060A0));
      expect(grey.r, grey.g);
      expect(grey.g, grey.b);
      // Light paper → white, dark ink → black.
      expect(applyFilter(MagnifierFilter.highContrast, const Color(0xFFE0DDD0)), white);
      expect(applyFilter(MagnifierFilter.highContrast, const Color(0xFF303030)), black);
    });

    test('inverted: white text on black', () {
      expect(applyFilter(MagnifierFilter.inverted, white), black);
      expect(applyFilter(MagnifierFilter.inverted, black), white);
    });

    test('black on yellow: paper turns yellow, ink stays black', () {
      expect(applyFilter(MagnifierFilter.blackOnYellow, white), const Color(0xFFFFFF00));
      expect(applyFilter(MagnifierFilter.blackOnYellow, black), black);
      final mid = applyFilter(MagnifierFilter.blackOnYellow, midGrey);
      expect(mid.b, 0);
      expect(mid.r, mid.g);
    });
  });

  group('zoom', () {
    test('clamps to 0..1', () {
      expect(clampZoom(-1), 0);
      expect(clampZoom(2), 1);
      expect(clampZoom(double.nan), 0);
    });

    test('buttons step on a 0.1 grid', () {
      expect(stepZoom(0.3, 1), closeTo(0.4, 1e-9));
      expect(stepZoom(0.35, 1), closeTo(0.4, 1e-9));
      expect(stepZoom(0.35, -1), closeTo(0.3, 1e-9));
      expect(stepZoom(0.3, -1), closeTo(0.2, 1e-9));
      expect(stepZoom(0.3000001, 1), closeTo(0.4, 1e-9));
      expect(stepZoom(0.95, 1), 1);
      expect(stepZoom(1, 1), 1);
      expect(stepZoom(0.05, -1), 0);
      expect(stepZoom(0, -1), 0);
    });

    test('pinch: doubling the finger distance adds 0.3', () {
      expect(pinchZoom(0.2, 1), closeTo(0.2, 1e-9));
      expect(pinchZoom(0.2, 2), closeTo(0.5, 1e-9));
      expect(pinchZoom(0.5, 0.5), closeTo(0.2, 1e-9));
      expect(pinchZoom(0.9, 8), 1);
      expect(pinchZoom(0.4, 0), 0.4);
    });

    test('percent', () {
      expect(zoomPercent(0.35), 35);
      expect(zoomPercent(1.5), 100);
    });
  });

  group('frozen picture pan/zoom', () {
    const viewport = Size(400, 600);

    test('the point under the fingers stays under them', () {
      const focal = Offset(100, 200);
      final v = ViewTransform.fromGesture(
        start: ViewTransform.identity,
        startFocal: focal,
        focal: focal,
        gestureScale: 2,
        viewport: viewport,
      );
      expect(v.scale, 2);
      expect(v.apply(focal), focal);
    });

    test('scale is limited to 1..max', () {
      final big = ViewTransform.fromGesture(
        start: ViewTransform.identity,
        startFocal: const Offset(200, 300),
        focal: const Offset(200, 300),
        gestureScale: 50,
        viewport: viewport,
      );
      expect(big.scale, ViewTransform.maxScale);
      final small = ViewTransform.fromGesture(
        start: big,
        startFocal: const Offset(200, 300),
        focal: const Offset(200, 300),
        gestureScale: 0.01,
        viewport: viewport,
      );
      expect(small.scale, 1);
      expect(small.offset, Offset.zero);
    });

    test('dragging never shows empty edges', () {
      const start = ViewTransform(scale: 2, offset: Offset(-200, -300));
      final right = ViewTransform.fromGesture(
        start: start,
        startFocal: const Offset(200, 300),
        focal: const Offset(2000, 3000),
        gestureScale: 1,
        viewport: viewport,
      );
      expect(right.offset, Offset.zero);
      final left = ViewTransform.fromGesture(
        start: start,
        startFocal: const Offset(200, 300),
        focal: const Offset(-2000, -3000),
        gestureScale: 1,
        viewport: viewport,
      );
      expect(left.offset, const Offset(-400, -600));
      // At 1× the picture can't move at all.
      final none = ViewTransform.fromGesture(
        start: ViewTransform.identity,
        startFocal: Offset.zero,
        focal: const Offset(50, 50),
        gestureScale: 1,
        viewport: viewport,
      );
      expect(none.isIdentity, isTrue);
    });
  });

  testWidgets('screen asks for the camera with an explanation first', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      (call) async => call.method == 'checkPermissionStatus' ? 0 : null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/permissions/methods'),
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [storageServiceProvider.overrideWithValue(storage)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const MagnifierScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Allow the camera'), findsOneWidget);
    expect(find.text('Allow camera'), findsOneWidget);
  });
}
