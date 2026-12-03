import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/core/services/storage_service.dart';
import 'package:utility_toolbox/features/sim_codes/sim_codes_data.dart';
import 'package:utility_toolbox/features/sim_codes/sim_codes_logic.dart';
import 'package:utility_toolbox/features/sim_codes/sim_codes_screen.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

void main() {
  group('dialUri', () {
    test('encodes # so the dialer keeps it', () {
      expect(dialUri('*111#').toString(), 'tel:*111%23');
      expect(dialUri('*121*1*4#').toString(), 'tel:*121*1*4%23');
      expect(dialUri('*780*3#').toString(), 'tel:*780*3%23');
      expect(dialUri('#31#').toString(), 'tel:%2331%23');
      expect(dialUri('121').toString(), 'tel:121');
      expect(dialUri(' *0# ').toString(), 'tel:*0%23');
    });

    test('never contains a raw # (would become a URI fragment)', () {
      for (final op in simOperators) {
        for (final c in op.codes.where((c) => !c.isSms)) {
          final uri = dialUri(c.code);
          expect(uri.toString().contains('#'), isFalse, reason: c.code);
          expect(uri.hasFragment, isFalse, reason: c.code);
          expect(Uri.decodeComponent(uri.path), c.code, reason: c.code);
        }
      }
    });
  });

  group('smsUri', () {
    test('pre-fills the body, URL-encoded', () {
      expect(smsUri('121', 'STOP').toString(), 'sms:121?body=STOP');
      expect(smsUri('234', 'INFO KUOTA').toString(), 'sms:234?body=INFO%20KUOTA');
      expect(smsUri('7421', '').toString(), 'sms:7421');
    });

    test('launchUriFor picks tel or sms', () {
      const dial = SimCode(SimCodeKind.balance, '*111#', source: 'x');
      const sms = SimCode.sms(SimCodeKind.packages, to: '121', text: 'STOP', source: 'x');
      expect(launchUriFor(dial).scheme, 'tel');
      expect(launchUriFor(sms).toString(), 'sms:121?body=STOP');
      expect(sms.display, '121');
    });
  });

  group('custom codes', () {
    test('validation and normalisation', () {
      expect(isValidCode('*123#'), isTrue);
      expect(isValidCode('*123*4 5#'), isTrue);
      expect(isValidCode('+923001234567'), isTrue);
      expect(isValidCode('*'), isFalse);
      expect(isValidCode(''), isFalse);
      expect(isValidCode('*12a#'), isFalse);
      expect(isValidCode('*${'1' * 40}#'), isFalse);
      expect(normalizeCode('*١٢٣#'), '*123#'); // Arabic-Indic
      expect(normalizeCode('*۱۲۳#'), '*123#'); // Urdu / Persian
      expect(normalizeCode('*१२३#'), '*123#'); // Devanagari
      expect(normalizeCode('*১২৩#'), '*123#'); // Bengali
      expect(normalizeCode('*123 * 4#'), '*123*4#');
    });

    test('round-trip through prefs JSON, skipping bad entries', () {
      const codes = [CustomSimCode('Weekly bundle', '*117*30#'), CustomSimCode('Ödeme', '*100#')];
      expect(decodeCustomCodes(encodeCustomCodes(codes)), codes);
      expect(decodeCustomCodes(null), isEmpty);
      expect(decodeCustomCodes('not json'), isEmpty);
      expect(decodeCustomCodes('{"l":"x"}'), isEmpty);
      expect(decodeCustomCodes('[{"l":"ok","c":"*1#"},{"l":"bad","c":"rm -rf"},{"x":1}]'), [
        const CustomSimCode('ok', '*1#'),
      ]);
    });
  });

  group('selection', () {
    test('defaultSimCountry only accepts supported regions', () {
      expect(defaultSimCountry('PK'), 'PK');
      expect(defaultSimCountry('in'), 'IN');
      expect(defaultSimCountry('US'), isNull);
      expect(defaultSimCountry(null), isNull);
    });

    test('toggleOperator keeps at most two (dual SIM)', () {
      var s = <String>[];
      s = toggleOperator(s, 'pk_jazz');
      s = toggleOperator(s, 'pk_zong');
      expect(s, ['pk_jazz', 'pk_zong']);
      s = toggleOperator(s, 'pk_ufone');
      expect(s, ['pk_zong', 'pk_ufone']);
      s = toggleOperator(s, 'pk_zong');
      expect(s, ['pk_ufone']);
      expect(toggleOperator(s, 'nope'), ['pk_ufone']);
    });
  });

  group('search', () {
    String kind(SimCodeKind k) => k.name;
    String country(String iso) => {'PK': 'Pakistan', 'IN': 'India', 'BD': 'Bangladesh', 'ID': 'Indonesia'}[iso]!;

    test('matches operator, kind, country and code across all countries', () {
      final jazz = searchSimCodes('jazz balance', kindLabel: kind, countryName: country);
      expect(jazz.map((h) => h.code.code), ['*111#']);

      final pk = searchSimCodes('pakistan care', kindLabel: kind, countryName: country);
      expect(pk.map((h) => h.code.code).toSet(), {'111', '310', '345', '333'});

      final byCode = searchSimCodes('*566#', kindLabel: kind, countryName: country);
      expect(byCode.single.operator.name, 'Grameenphone');

      expect(searchSimCodes('  ', kindLabel: kind, countryName: country), isEmpty);
      expect(searchSimCodes('zzzz', kindLabel: kind, countryName: country), isEmpty);
    });
  });

  group('data file', () {
    test('every entry is well formed', () {
      final ids = <String>{};
      for (final op in simOperators) {
        expect(ids.add(op.id), isTrue, reason: 'duplicate ${op.id}');
        expect(simCountries, contains(op.country), reason: op.id);
        expect(op.codes, isNotEmpty, reason: op.id);
        final kinds = <SimCodeKind>{};
        for (final c in op.codes) {
          expect(kinds.add(c.kind), isTrue, reason: '${op.id} has two ${c.kind}');
          expect(c.source.trim(), isNotEmpty, reason: '${op.id} ${c.kind}');
          if (c.isSms) {
            expect(RegExp(r'^\d{3,6}$').hasMatch(c.sms!), isTrue, reason: '${op.id} ${c.kind}');
          } else {
            expect(isValidCode(c.code), isTrue, reason: '${op.id} ${c.code}');
            expect(normalizeCode(c.code), c.code, reason: '${op.id} ${c.code}');
          }
        }
      }
      for (final iso in simCountries) {
        expect(simOperatorsIn(iso), isNotEmpty, reason: iso);
      }
      expect(simCodesLastChecked, isNotEmpty);
    });

    test('spot-check codes against their sources', () {
      String? code(String id, SimCodeKind k) => simOperatorById(id)?.codeFor(k)?.code;
      expect(code('pk_jazz', SimCodeKind.balance), '*111#');
      expect(code('pk_zong', SimCodeKind.data), '*102#');
      expect(code('pk_telenor', SimCodeKind.balance), '*444#');
      expect(code('pk_ufone', SimCodeKind.myNumber), '*780*3#');
      expect(code('in_airtel', SimCodeKind.myNumber), '*282#');
      expect(code('bd_gp', SimCodeKind.balance), '*566#');
      expect(code('id_telkomsel', SimCodeKind.myNumber), '*808#');
      expect(simOperatorById('nope'), isNull);
    });
  });

  group('SimCodesScreen', () {
    for (final (locale, scale) in [(const Locale('en'), 1.0), (const Locale('ur'), 2.0)]) {
      testWidgets('first run → pick network → dial ($locale ×$scale)', (tester) async {
        await _pumpScreen(tester, locale: locale, textScale: scale);
        final l = await AppLocalizations.delegate.load(locale);
        // Device region in tests is US → no country preselected.
        expect(find.text(l.simCodesCountry), findsOneWidget);
        await tester.tap(find.text(l.simCodesCountryPK));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Jazz'), 200, scrollable: _vertical());
        await tester.tap(find.text('Jazz'));
        await tester.pumpAndSettle();
        expect(find.text(l.simCodesSimSlot(1)), findsOneWidget);
        // Done is pinned below the list, always reachable.
        await tester.tap(find.text(l.commonDone));
        await tester.pumpAndSettle();

        expect(find.text('*111#'), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getStringList('sim_codes_operators'), ['pk_jazz']);
        expect(prefs.getString('sim_codes_country'), 'PK');

        final launched = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            launched.add(call.arguments is Map ? (call.arguments as Map)['url'] : call.arguments);
            return false; // no dialer in tests → friendly snackbar
          },
        );
        await tester.tap(find.text(l.simCodesDial).first);
        await tester.pumpAndSettle();
        expect(launched, ['tel:*111%23']);
        expect(find.text(l.simCodesOpenFailed), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('dual SIM switch, search and custom codes', (tester) async {
      await _pumpScreen(
        tester,
        prefs: {
          'sim_codes_country': 'PK',
          'sim_codes_operators': ['pk_jazz', 'pk_zong'],
          'sim_codes_custom': encodeCustomCodes([const CustomSimCode('My bundle', '*117*30#')]),
        },
      );
      expect(find.text('*111#'), findsOneWidget);
      await tester.tap(find.text('Zong'));
      await tester.pumpAndSettle();
      expect(find.text('*222#'), findsOneWidget);
      expect(find.text('*111#'), findsNothing);

      await tester.scrollUntilVisible(find.text('My bundle'), 300, scrollable: _vertical());
      expect(find.text('*117*30#'), findsOneWidget);

      await tester.scrollUntilVisible(find.byType(TextField), -300, scrollable: _vertical());
      await tester.enterText(find.byType(TextField), 'grameenphone balance');
      await tester.pumpAndSettle();
      expect(find.text('*566#'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'qqqq');
      await tester.pumpAndSettle();
      expect(find.text('No codes found'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  double textScale = 1,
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
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const SimCodesScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _vertical() => find
    .byWidgetPredicate(
      (w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.vertical,
    )
    .hitTestable()
    .first;
