import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/core/files/output_record.dart';
import 'package:utility_toolbox/features/home/widgets/recent_files_logic.dart';
import 'package:utility_toolbox/features/home/widgets/recent_files_strip.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

OutputRecord rec(
  String id,
  DateTime createdAt, {
  String? location,
  String mime = 'application/pdf',
  String? name,
}) => OutputRecord(
  id: id,
  name: name ?? '$id.pdf',
  location: location ?? '/files/$id.pdf',
  mimeType: mime,
  toolId: 'image_to_pdf',
  createdAt: createdAt,
);

void main() {
  final now = DateTime(2026, 12, 3, 15, 30);

  group('pickRecentFiles', () {
    test('newest first, capped at max', () {
      final records = [
        for (var i = 0; i < 15; i++)
          rec('f$i', now.subtract(Duration(hours: i))),
      ]..shuffle();
      final picked = pickRecentFiles(records, max: 10);
      expect(picked, hasLength(10));
      expect(picked.first.id, 'f0');
      expect(picked.last.id, 'f9');
    });

    test('skips plain paths that no longer exist, keeps content URIs', () {
      final records = [
        rec('gone', now),
        rec(
          'uri',
          now.subtract(const Duration(minutes: 1)),
          location: 'content://media/external/file/12',
        ),
        rec('here', now.subtract(const Duration(minutes: 2))),
      ];
      final picked = pickRecentFiles(
        records,
        exists: (p) => p.contains('here'),
      );
      expect(picked.map((r) => r.id), ['uri', 'here']);
    });

    test('one entry per location', () {
      final records = [
        rec('a', now, location: '/x.pdf'),
        rec('b', now.subtract(const Duration(minutes: 5)), location: '/x.pdf'),
      ];
      expect(pickRecentFiles(records).map((r) => r.id), ['a']);
    });

    test('empty in, empty out', () {
      expect(pickRecentFiles(const []), isEmpty);
    });
  });

  group('relativeTimeOf', () {
    RelativeTime ago(Duration d) => relativeTimeOf(now.subtract(d), now);

    test('just now under a minute and for future times', () {
      expect(ago(const Duration(seconds: 30)).unit, RelativeTimeUnit.justNow);
      expect(
        relativeTimeOf(now.add(const Duration(hours: 1)), now).unit,
        RelativeTimeUnit.justNow,
      );
    });

    test('minutes under an hour', () {
      expect(
        ago(const Duration(minutes: 1)),
        const RelativeTime(RelativeTimeUnit.minutes, 1),
      );
      expect(
        ago(const Duration(minutes: 59)),
        const RelativeTime(RelativeTimeUnit.minutes, 59),
      );
    });

    test('hours on the same day', () {
      expect(
        ago(const Duration(hours: 2, minutes: 10)),
        const RelativeTime(RelativeTimeUnit.hours, 2),
      );
    });

    test('a few hours across midnight is still hours, not yesterday', () {
      final at1am = DateTime(2026, 12, 3, 1, 0);
      expect(
        relativeTimeOf(DateTime(2026, 12, 2, 23, 0), at1am),
        const RelativeTime(RelativeTimeUnit.hours, 2),
      );
    });

    test('previous calendar day is yesterday', () {
      expect(
        relativeTimeOf(DateTime(2026, 12, 2, 9, 0), now).unit,
        RelativeTimeUnit.yesterday,
      );
    });

    test('days within a week, then a date', () {
      expect(
        relativeTimeOf(DateTime(2026, 11, 30, 20, 0), now),
        const RelativeTime(RelativeTimeUnit.days, 3),
      );
      expect(
        relativeTimeOf(DateTime(2026, 11, 20), now).unit,
        RelativeTimeUnit.date,
      );
    });
  });

  test('relativeTimeText (English)', () async {
    final l = await AppLocalizations.delegate.load(const Locale('en'));
    String text(RelativeTime r) => relativeTimeText(r, l, () => 'Nov 20');
    expect(text(const RelativeTime(RelativeTimeUnit.justNow)), 'Just now');
    expect(text(const RelativeTime(RelativeTimeUnit.minutes, 5)), '5 min ago');
    expect(text(const RelativeTime(RelativeTimeUnit.hours, 2)), '2 h ago');
    expect(text(const RelativeTime(RelativeTimeUnit.yesterday)), 'Yesterday');
    expect(text(const RelativeTime(RelativeTimeUnit.days, 3)), '3 days ago');
    expect(text(const RelativeTime(RelativeTimeUnit.date)), 'Nov 20');
  });

  group('RecentFilesSection', () {
    Widget host(List<OutputRecord> records, {VoidCallback? onSeeAll}) =>
        ProviderScope(
          overrides: [recentFilesProvider.overrideWithValue(records)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: RecentFilesSection(onSeeAll: onSeeAll)),
          ),
        );

    testWidgets('hidden when there are no files', (tester) async {
      await tester.pumpWidget(host(const []));
      expect(find.text('Recent files'), findsNothing);
    });

    testWidgets('shows files and See all switches tabs', (tester) async {
      var tapped = 0;
      final records = [
        rec('report', DateTime.now().subtract(const Duration(hours: 2))),
        rec(
          'notes',
          DateTime.now().subtract(const Duration(days: 30)),
          mime: 'text/plain',
          name: 'notes.txt',
        ),
      ];
      await tester.pumpWidget(host(records, onSeeAll: () => tapped++));
      expect(find.text('Recent files'), findsOneWidget);
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('2 h ago'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('TXT'), findsOneWidget);
      await tester.tap(find.text('See all'));
      expect(tapped, 1);
    });

    testWidgets('no overflow at large font scale', (tester) async {
      final records = [rec('a', DateTime.now())];
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: host(records, onSeeAll: () {}),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
