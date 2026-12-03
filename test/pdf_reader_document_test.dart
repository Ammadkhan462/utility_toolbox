import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/core/intents/incoming_intent.dart';
import 'package:utility_toolbox/core/tools/tool_input.dart';
import 'package:utility_toolbox/features/pdf_reader/services/pdf_text_worker.dart';
import 'package:utility_toolbox/features/pdf_reader/services/reader_document.dart';

Future<Uint8List> makePdf({int pages = 3, String? password, bool landscapeSecond = false}) async {
  final doc = sf.PdfDocument();
  final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 18);
  for (var i = 0; i < pages; i++) {
    final page = doc.pages.add();
    page.graphics.drawString(
      'Page ${i + 1} hello world',
      font,
      bounds: const Rect.fromLTWH(20, 20, 400, 40),
    );
    if (i == 1) page.graphics.drawString('needle in a haystack', font, bounds: const Rect.fromLTWH(20, 200, 400, 40));
  }
  if (password != null) {
    doc.security.userPassword = password;
    doc.security.ownerPassword = password;
  }
  final bytes = Uint8List.fromList(await doc.save());
  doc.dispose();
  return bytes;
}

void main() {
  const loader = ReaderDocumentLoader();

  group('ReaderDocumentLoader', () {
    test('opens a PDF and reads page sizes', () async {
      final doc = await loader.open(await makePdf(pages: 4));
      expect(doc.pageCount, 4);
      expect(doc.encrypted, isFalse);
      expect(doc.pages.first.aspect, closeTo(595 / 842, 0.02));
    });

    test('a broken file is reported as invalid, not thrown raw', () async {
      await expectLater(
        loader.open(Uint8List.fromList('hello, I am not a pdf'.codeUnits)),
        throwsA(isA<ReaderOpenException>().having((e) => e.problem, 'problem', ReaderOpenProblem.invalid)),
      );
    });

    test('missing file', () async {
      await expectLater(
        loader.readBytes('${Directory.systemTemp.path}/definitely_missing_${DateTime.now().microsecondsSinceEpoch}.pdf'),
        throwsA(isA<ReaderOpenException>().having((e) => e.problem, 'problem', ReaderOpenProblem.missing)),
      );
    });

    test('password flow: ask, reject wrong, decrypt with the right one', () async {
      final locked = await makePdf(pages: 2, password: 'secret');
      await expectLater(
        loader.open(locked),
        throwsA(isA<ReaderOpenException>().having((e) => e.problem, 'problem', ReaderOpenProblem.needsPassword)),
      );
      await expectLater(
        loader.unlock(locked, 'nope'),
        throwsA(isA<ReaderOpenException>().having((e) => e.problem, 'problem', ReaderOpenProblem.wrongPassword)),
      );
      final doc = await loader.unlock(locked, 'secret');
      expect(doc.pageCount, 2);
      expect(doc.encrypted, isTrue);
      // The decrypted copy opens without any password.
      final plain = await loader.open(doc.bytes);
      expect(plain.pageCount, 2);
    });
  });

  group('PdfTextWorker', () {
    test('finds matches with boxes and extracts page text', () async {
      final worker = await PdfTextWorker.spawn(await makePdf(pages: 3));
      addTearDown(worker.dispose);

      final events = await worker.search('Needle').toList();
      final hits = events.whereType<SearchPageHits>().where((e) => e.rects.isNotEmpty).toList();
      expect(hits, hasLength(1));
      expect(hits.single.page, 1);
      final box = hits.single.rects.single;
      expect(box.width, greaterThan(0));
      expect(box.top, greaterThan(150));
      expect(events.last, isA<SearchDone>().having((e) => e.hasAnyText, 'hasAnyText', isTrue));

      final text = await worker.pageText(2);
      expect(text, contains('Page 3'));
    });

    test('a new search replaces the previous one', () async {
      final worker = await PdfTextWorker.spawn(await makePdf(pages: 30));
      addTearDown(worker.dispose);
      final first = worker.search('hello').toList();
      final second = await worker.search('haystack').toList();
      await first; // closed early, without error
      final pages = second.whereType<SearchPageHits>().where((e) => e.rects.isNotEmpty).map((e) => e.page);
      expect(pages, [1]);
    });
  });

  group('IncomingIntent', () {
    test('"Open with" PDFs and photos are marked fromView', () async {
      final pdf = await IncomingIntent.parse({
        'kind': 'files',
        'mimeType': 'application/pdf',
        'paths': ['/c/1_0_a.pdf'],
        'source': 'view',
      });
      expect(pdf, isA<FilesIntent>().having((i) => i.fromView, 'fromView', isTrue).having((i) => i.kind, 'kind', InputKind.pdf));

      final photo = await IncomingIntent.parse({
        'kind': 'files',
        'mimeType': 'image/jpeg',
        'paths': ['/c/1_0_a.jpg'],
        'source': 'view',
      });
      expect(photo, isA<FilesIntent>().having((i) => i.fromView, 'fromView', isTrue).having((i) => i.kind, 'kind', InputKind.image));
    });

    test('shared files keep asking which tool to use', () async {
      final shared = await IncomingIntent.parse({
        'kind': 'files',
        'mimeType': 'application/pdf',
        'paths': ['/c/a.pdf', '/c/b.pdf'],
      });
      expect(shared, isA<FilesIntent>().having((i) => i.fromView, 'fromView', isFalse));
    });
  });
}
