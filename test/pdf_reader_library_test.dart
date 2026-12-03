import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/library_logic.dart';

LibraryEntry entry(String id, {int minutesAgo = 0, int size = 1000, int pages = 10, int page = 0}) {
  final now = DateTime(2026, 12, 3, 12);
  return LibraryEntry(
    id: id,
    title: 'Doc $id',
    relativePath: '$id/Doc $id.pdf',
    sizeBytes: size,
    fingerprint: 'fp-$id',
    addedAt: now.subtract(const Duration(days: 30)),
    openedAt: now.subtract(Duration(minutes: minutesAgo)),
    pageCount: pages,
    lastPage: page,
  );
}

void main() {
  group('LibraryEntry JSON', () {
    test('round trip keeps every field', () {
      final e = entry('a', page: 4).copyWith(locked: true, hasThumb: true);
      final back = decodeLibrary(encodeLibrary([e])).single;
      expect(back.id, 'a');
      expect(back.title, 'Doc a');
      expect(back.relativePath, 'a/Doc a.pdf');
      expect(back.sizeBytes, 1000);
      expect(back.fingerprint, 'fp-a');
      expect(back.openedAt, e.openedAt);
      expect(back.pageCount, 10);
      expect(back.lastPage, 4);
      expect(back.locked, isTrue);
      expect(back.hasThumb, isTrue);
    });

    test('decoding is forgiving', () {
      expect(decodeLibrary(null), isEmpty);
      expect(decodeLibrary('not json'), isEmpty);
      expect(decodeLibrary('{"docs": 3}'), isEmpty);
      final list = decodeLibrary(
        '{"docs":[{"id":"x"},{"id":"a","path":"a/a.pdf","page":99,"pages":5},'
        '{"id":"a","path":"dup.pdf"},7]}',
      );
      expect(list, hasLength(1));
      expect(list.single.lastPage, 4); // clamped into the document
    });

    test('decoded list is newest first', () {
      final list = decodeLibrary(encodeLibrary([entry('old', minutesAgo: 90), entry('new')]));
      expect(list.map((e) => e.id), ['new', 'old']);
    });
  });

  group('eviction', () {
    test('keeps the newest documents up to the count', () {
      final docs = [for (var i = 0; i < 5; i++) entry('d$i', minutesAgo: i)];
      expect(evictionVictims(docs, maxCount: 3), ['d3', 'd4']);
      expect(evictionVictims(docs, maxCount: 30), isEmpty);
    });

    test('keeps total size under the cap, oldest go first', () {
      final docs = [
        entry('new', minutesAgo: 0, size: 100),
        entry('mid', minutesAgo: 5, size: 200),
        entry('old', minutesAgo: 9, size: 300),
      ];
      expect(evictionVictims(docs, maxBytes: 350), ['old']);
      expect(evictionVictims(docs, maxBytes: 250), ['mid', 'old']);
    });

    test('never evicts the document being opened', () {
      final docs = [entry('a', minutesAgo: 0, size: 100), entry('big', minutesAgo: 50, size: 900)];
      expect(evictionVictims(docs, maxBytes: 1000, keepId: 'big'), isEmpty);
      expect(evictionVictims(docs, maxBytes: 950, keepId: 'big'), ['a']);
      expect(evictionVictims(docs, maxCount: 1, keepId: 'big'), ['a']);
    });
  });

  group('names', () {
    test('titleFromPath strips the share-copy prefix and extension', () {
      expect(titleFromPath('/data/cache/incoming/1733200000000_0_Invoice March.pdf'), 'Invoice March');
      expect(titleFromPath(r'C:\x\report_2024_final.PDF'), 'report 2024 final');
      expect(titleFromPath('/a/.pdf'), '');
      expect(displayFileName('/c/1733200000000_2_IMG-001.jpg'), 'IMG-001.jpg');
      expect(displayFileName('/c/IMG_1.jpg'), 'IMG_1.jpg');
    });

    test('safePdfFileName', () {
      expect(safePdfFileName('Invoice: March/April?'), 'Invoice_ March_April_.pdf');
      expect(safePdfFileName(''), 'document.pdf');
      expect(safePdfFileName('...hidden'), 'hidden.pdf');
      expect(safePdfFileName('x' * 200).length, 84);
    });
  });

  test('fingerprint is stable and depends on content and size', () {
    final head = Uint8List.fromList([1, 2, 3]);
    final tail = Uint8List.fromList([9]);
    expect(fileFingerprint(head, tail, 10), fileFingerprint(head, tail, 10));
    expect(fileFingerprint(head, tail, 10), isNot(fileFingerprint(head, tail, 11)));
    expect(fileFingerprint(head, tail, 10), isNot(fileFingerprint(head, Uint8List.fromList([8]), 10)));
  });

  test('reading progress', () {
    expect(readingProgress(0, 0), 0);
    expect(readingProgress(0, 4), 0.25);
    expect(readingProgress(3, 4), 1);
    expect(readingProgress(10, 4), 1);
  });

  test('timeAgo buckets', () {
    final now = DateTime(2026, 12, 3, 15, 0);
    expect(timeAgo(now, now), (AgoUnit.justNow, 0));
    expect(timeAgo(now.add(const Duration(minutes: 5)), now), (AgoUnit.justNow, 0));
    expect(timeAgo(now.subtract(const Duration(minutes: 12)), now), (AgoUnit.minutes, 12));
    expect(timeAgo(DateTime(2026, 12, 3, 9), now), (AgoUnit.hours, 6));
    expect(timeAgo(DateTime(2026, 12, 2, 22), now), (AgoUnit.yesterday, 1));
    expect(timeAgo(DateTime(2026, 11, 29, 10), now), (AgoUnit.days, 4));
    expect(timeAgo(DateTime(2026, 10, 1), now).$1, AgoUnit.date);
  });
}
