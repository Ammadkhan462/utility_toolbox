import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_math.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_screen.dart';
import 'package:utility_toolbox/features/sound_meter/sound_meter_widgets.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

void main() {
  group('dB maths', () {
    test('full-scale sine is about -3 dBFS, half amplitude 6 dB lower', () {
      List<int> sine(double amp) => [for (var i = 0; i < 1600; i++) (amp * math.sin(2 * math.pi * 440 * i / 16000)).round()];
      final full = dbfsFromRms(rmsOf(sine(32767)));
      final half = dbfsFromRms(rmsOf(sine(32767 / 2)));
      expect(full, closeTo(-3.01, 0.05));
      expect(full - half, closeTo(6.02, 0.05));
    });

    test('DC offset is removed', () {
      expect(rmsOf(List.filled(100, 500)), 0);
      expect(rmsOf([1000, -1000, 1000, -1000]), closeTo(1000, 1e-9));
      expect(rmsOf([1500, -500, 1500, -500]), closeTo(1000, 1e-9));
      expect(rmsOf(const []), 0);
    });

    test('silence and bad input hit the floor', () {
      expect(dbfsFromRms(0), dbfsFloor);
      expect(dbfsFromRms(-1), dbfsFloor);
      expect(dbfsFromRms(double.nan), dbfsFloor);
      expect(dbfsFromRms(1e-9), dbfsFloor);
      expect(dbfsFromRms(pcmFullScale), closeTo(0, 1e-9));
      expect(dbfsFromRms(1), closeTo(-90.31, 0.01));
    });

    test('SPL estimate uses the default offset, user offset is clamped to ±20', () {
      expect(splFromDbfs(-55), closeTo(35, 1e-9)); // quiet room
      expect(splFromDbfs(-55, userOffset: 5), closeTo(40, 1e-9));
      expect(splFromDbfs(-55, userOffset: 50), closeTo(55, 1e-9));
      expect(splFromDbfs(-55, userOffset: -50), closeTo(15, 1e-9));
      expect(splFromDbfs(dbfsFloor), 0); // never negative
      expect(clampUserOffset(double.nan), 0);
    });

    test('digital silence detection', () {
      expect(isDigitalSilence(dbfsFloor), isTrue);
      expect(isDigitalSilence(-90.3), isFalse);
    });

    test('gauge fraction is clamped to the visible range', () {
      expect(gaugeFraction(gaugeMinDb), 0);
      expect(gaugeFraction(gaugeMaxDb), 1);
      expect(gaugeFraction(70), closeTo(0.5, 1e-9));
      expect(gaugeFraction(0), 0);
      expect(gaugeFraction(200), 1);
    });
  });

  group('LevelStats', () {
    test('empty stats have no values', () {
      final s = LevelStats();
      expect(s.min, isNull);
      expect(s.max, isNull);
      expect(s.average, isNull);
    });

    test('tracks min and max', () {
      final s = LevelStats();
      for (final v in [50.0, 42.0, 71.0, 60.0]) {
        s.add(v);
      }
      expect(s.min, 42);
      expect(s.max, 71);
      expect(s.count, 4);
    });

    test('average is energy based (Leq), not the mean of dB numbers', () {
      final s = LevelStats()
        ..add(60)
        ..add(60);
      expect(s.average, closeTo(60, 1e-9));
      final t = LevelStats()
        ..add(60)
        ..add(70);
      // 10·log10((10^6 + 10^7) / 2) = 67.40 dB, louder than the plain mean 65.
      expect(t.average, closeTo(67.40, 0.01));
    });

    test('works with negative dBFS and huge spreads without overflow', () {
      final s = LevelStats()
        ..add(-100)
        ..add(0)
        ..add(-100);
      expect(s.average, closeTo(-4.77, 0.01));
      expect(s.average!.isFinite, isTrue);
    });

    test('ignores NaN/infinite and resets', () {
      final s = LevelStats()
        ..add(double.nan)
        ..add(double.infinity)
        ..add(40);
      expect(s.count, 1);
      s.reset();
      expect(s.count, 0);
      expect(s.average, isNull);
      s.add(30);
      expect(s.min, 30);
      expect(s.average, closeTo(30, 1e-9));
    });
  });

  test('LevelHistory keeps the newest values in order', () {
    final h = LevelHistory(capacity: 3);
    expect(h.isEmpty, isTrue);
    h
      ..add(1)
      ..add(2);
    expect(h.toList(), [1, 2]);
    h
      ..add(3)
      ..add(4)
      ..add(5);
    expect(h.toList(), [3, 4, 5]);
    expect(h[0], 3);
    expect(h.length, 3);
    h.clear();
    expect(h.toList(), isEmpty);
    expect(LevelHistory().capacity, 300); // 30 s × 10 per second
  });

  test('bands and reference sounds', () {
    expect(bandFor(20), NoiseBand.faint);
    expect(bandFor(35), NoiseBand.quiet);
    expect(bandFor(60), NoiseBand.moderate);
    expect(bandFor(80), NoiseBand.loud);
    expect(bandFor(90), NoiseBand.veryLoud);
    expect(bandFor(105), NoiseBand.harmful);
    expect(nearestReference(10), SoundReference.whisper);
    expect(nearestReference(58), SoundReference.conversation);
    expect(nearestReference(82), SoundReference.traffic);
    expect(nearestReference(130), SoundReference.concert);
    expect(SoundReference.values.map((r) => r.db), [30, 60, 80, 110]);
  });

  group('SoundMeterModel', () {
    test('skips warm-up blocks after each start', () {
      final m = SoundMeterModel(warmupBlocks: 2)..restart();
      expect(m.add(-50), isFalse);
      expect(m.add(-50), isFalse);
      expect(m.add(-50), isTrue);
      expect(m.current, closeTo(40, 1e-9));
    });

    test('min/avg/max follow readings and the calibration', () {
      final m = SoundMeterModel(warmupBlocks: 0);
      for (final v in [-60.0, -40.0, -50.0]) {
        m.add(v);
      }
      expect(m.min, closeTo(30, 1e-9));
      expect(m.max, closeTo(50, 1e-9));
      expect(m.current, closeTo(40, 1e-9));
      final avg = m.average!;
      m.userOffset = 5;
      expect(m.min, closeTo(35, 1e-9));
      expect(m.max, closeTo(55, 1e-9));
      expect(m.average, closeTo(avg + 5, 1e-9));
      expect(m.historySpl(0), closeTo(35, 1e-9));
    });

    test('digital silence is kept out of the stats and flagged after a while', () {
      final m = SoundMeterModel(warmupBlocks: 0, silenceBlocks: 3);
      m.add(-60);
      for (var i = 0; i < 2; i++) {
        expect(m.add(dbfsFloor), isFalse);
      }
      expect(m.micSilent, isFalse);
      m.add(dbfsFloor);
      expect(m.micSilent, isTrue);
      expect(m.min, closeTo(30, 1e-9));
      expect(m.history.length, 1);
      m.add(-55);
      expect(m.micSilent, isFalse);
    });

    test('reset clears stats and graph but keeps calibration', () {
      final m = SoundMeterModel(warmupBlocks: 0)..userOffset = 3;
      m.add(-50);
      m.reset();
      expect(m.current, isNull);
      expect(m.max, isNull);
      expect(m.history.isEmpty, isTrue);
      expect(m.userOffset, 3);
    });
  });

  test('level colours go from green to red', () {
    expect(levelColor(20), const Color(0xFF1FB85F));
    expect(levelColor(130), const Color(0xFFD50000));
    expect(levelColor(72).r, greaterThan(levelColor(40).r));
  });

  group('screen', () {
    // permission_handler status codes: 0 denied, 1 granted, 4 permanently denied.
    void mockPermission(int status) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/permissions/methods'),
        (call) async => call.method == 'checkPermissionStatus' ? status : null,
      );
    }

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/permissions/methods'),
        null,
      );
    });

    Future<void> pump(WidgetTester tester, {Locale locale = const Locale('en'), double textScale = 1}) async {
      SharedPreferences.setMockInitialValues({});
      final storage = StorageService(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storageServiceProvider.overrideWithValue(storage)],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const SoundMeterScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('asks for the microphone with an explanation first', (tester) async {
      mockPermission(0);
      await pump(tester);
      expect(find.text('Allow the microphone'), findsOneWidget);
      expect(find.text('Allow microphone'), findsOneWidget);
    });

    testWidgets('permanently denied points to Settings', (tester) async {
      mockPermission(4);
      await pump(tester);
      expect(find.text('Open settings'), findsOneWidget);
    });

    testWidgets('permission page fits in RTL with large text', (tester) async {
      mockPermission(0);
      await pump(tester, locale: const Locale('ur'), textScale: 2);
      expect(find.text('مائیکروفون کی اجازت دیں'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('granted: meter page lays out, mic failure is explained', (tester) async {
      mockPermission(1);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await pump(tester, textScale: 1.6);
      // The test host has no Android mic, so the stream fails immediately.
      expect(find.text("The microphone couldn’t start on this phone."), findsOneWidget);
      expect(find.byType(SoundGauge), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('meter widgets render in dark mode with large text and RTL', (tester) async {
      final model = SoundMeterModel(warmupBlocks: 0);
      for (var i = 0; i < 50; i++) {
        model.add(-60 + 30 * math.sin(i / 5));
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(size: Size(360, 800), textScaler: TextScaler.linear(1.8)),
            child: Scaffold(
              body: ListView(
                children: [
                  SoundGauge(db: model.current, peak: model.max, active: true),
                  Row(
                    children: [
                      Expanded(child: StatTile(label: 'Min', value: model.min, icon: Icons.south)),
                      Expanded(child: StatTile(label: 'Max', value: model.max, icon: Icons.north)),
                    ],
                  ),
                  LevelGraph(model: model, repaint: ValueNotifier(0)),
                  ReferenceScale(db: model.current),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SoundGauge), findsOneWidget);
    });
  });
}
