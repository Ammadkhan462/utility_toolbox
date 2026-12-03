import 'package:utility_toolbox/core/files/output_record.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// How many My Files entries the home "Recent files" strip shows.
const int kRecentFilesMax = 10;

/// The newest [max] records for the home strip: newest first, one entry per
/// location, and without plain file paths that no longer exist ([exists] is
/// injectable for tests). `content://` entries can only be checked
/// natively, so they are kept and handled when tapped.
List<OutputRecord> pickRecentFiles(
  Iterable<OutputRecord> records, {
  int max = kRecentFilesMax,
  bool Function(String path)? exists,
}) {
  final sorted = records.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  final seen = <String>{};
  final out = <OutputRecord>[];
  for (final r in sorted) {
    if (out.length >= max) break;
    if (!seen.add(r.location)) continue;
    if (!r.isContentUri && exists != null && !exists(r.location)) continue;
    out.add(r);
  }
  return out;
}

enum RelativeTimeUnit { justNow, minutes, hours, yesterday, days, date }

/// A coarse "how long ago", e.g. (hours, 2) → "2 h ago".
class RelativeTime {
  const RelativeTime(this.unit, [this.count = 0]);

  final RelativeTimeUnit unit;
  final int count;

  @override
  bool operator ==(Object other) =>
      other is RelativeTime && other.unit == unit && other.count == count;

  @override
  int get hashCode => Object.hash(unit, count);

  @override
  String toString() => 'RelativeTime($unit, $count)';
}

/// Buckets [then] relative to [now]: under a minute → just now, under an
/// hour → minutes, under a day → hours, the previous calendar day →
/// yesterday, up to a week → days, otherwise a plain date. Future times
/// (clock changes) count as just now.
RelativeTime relativeTimeOf(DateTime then, DateTime now) {
  final diff = now.difference(then);
  if (diff.inMinutes < 1) return const RelativeTime(RelativeTimeUnit.justNow);
  if (diff.inHours < 1) {
    return RelativeTime(RelativeTimeUnit.minutes, diff.inMinutes);
  }
  final days = _calendarDaysBetween(then, now);
  if (days == 0 || diff.inHours < 6) {
    return RelativeTime(RelativeTimeUnit.hours, diff.inHours);
  }
  if (days == 1) return const RelativeTime(RelativeTimeUnit.yesterday);
  if (days < 7) return RelativeTime(RelativeTimeUnit.days, days);
  return const RelativeTime(RelativeTimeUnit.date);
}

int _calendarDaysBetween(DateTime a, DateTime b) {
  final da = DateTime(a.year, a.month, a.day);
  final db = DateTime(b.year, b.month, b.day);
  // Rounded hours/24 so a DST shift (23 or 25 hour day) still counts as 1.
  return (db.difference(da).inHours / 24).round();
}

/// Localized text for [rel]; [formatDate] renders the `date` bucket.
String relativeTimeText(
  RelativeTime rel,
  AppLocalizations l,
  String Function() formatDate,
) => switch (rel.unit) {
  RelativeTimeUnit.justNow => l.homeTimeJustNow,
  RelativeTimeUnit.minutes => l.homeTimeMinutesAgo(rel.count),
  RelativeTimeUnit.hours => l.homeTimeHoursAgo(rel.count),
  RelativeTimeUnit.yesterday => l.homeTimeYesterday,
  RelativeTimeUnit.days => l.homeTimeDaysAgo(rel.count),
  RelativeTimeUnit.date => formatDate(),
};
