import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';

/// Progress of one search.
sealed class SearchEvent {
  const SearchEvent();
}

/// Matches on [page] (boxes in page points, unnormalised).
class SearchPageHits extends SearchEvent {
  const SearchPageHits(this.page, this.rects, this.scanned, this.total);

  final int page;
  final List<Rect> rects;
  final int scanned;
  final int total;
}

class SearchDone extends SearchEvent {
  const SearchDone({required this.hasAnyText});

  /// False when no page had extractable text (a scanned document).
  final bool hasAnyText;
}

/// A long-lived background isolate that keeps the PDF parsed for text work
/// (search, read aloud), so each search doesn't parse the file again and the
/// UI thread never does any of it.
///
/// Page text is cached inside the isolate after the first pass, which makes
/// every later search fast: only pages that can contain the query are given
/// to the (slow) exact search that returns match boxes.
class PdfTextWorker {
  PdfTextWorker._(this._isolate, this._send, this._inbox);

  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _inbox;
  final Map<int, StreamController<SearchEvent>> _searches = {};
  final Map<int, Completer<String>> _texts = {};
  int _nextId = 0;
  int? _activeSearch;
  bool _closed = false;

  static Future<PdfTextWorker> spawn(Uint8List bytes) async {
    final inbox = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerMain,
      [inbox.sendPort, TransferableTypedData.fromList([bytes])],
    );
    final ready = Completer<SendPort>();
    late PdfTextWorker worker;
    inbox.listen((msg) {
      if (!ready.isCompleted) {
        if (msg is SendPort) {
          ready.complete(msg);
        } else {
          ready.completeError(StateError('worker failed'));
        }
        return;
      }
      worker._onMessage(msg);
    });
    try {
      final send = await ready.future;
      worker = PdfTextWorker._(isolate, send, inbox);
      return worker;
    } catch (_) {
      inbox.close();
      isolate.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  void _onMessage(Object? msg) {
    if (msg is! List || msg.isEmpty) return;
    switch (msg[0]) {
      case 'hits':
        final id = msg[1] as int;
        final flat = msg[5] as List;
        final rects = <Rect>[
          for (var i = 0; i + 3 < flat.length; i += 4)
            Rect.fromLTWH(
              (flat[i] as num).toDouble(),
              (flat[i + 1] as num).toDouble(),
              (flat[i + 2] as num).toDouble(),
              (flat[i + 3] as num).toDouble(),
            ),
        ];
        _searches[id]?.add(SearchPageHits(msg[2] as int, rects, msg[3] as int, msg[4] as int));
      case 'done':
        final id = msg[1] as int;
        final c = _searches.remove(id);
        c?.add(SearchDone(hasAnyText: msg[2] == true));
        c?.close();
      case 'text':
        _texts.remove(msg[1] as int)?.complete(msg[2] as String);
      case 'error':
        final id = msg[1] as int;
        _texts.remove(id)?.complete('');
        final c = _searches.remove(id);
        c?.add(const SearchDone(hasAnyText: false));
        c?.close();
    }
  }

  /// Searches the whole document; starting a new search cancels the last.
  /// Listening to the stream is required; cancelling it stops the search.
  Stream<SearchEvent> search(String query) {
    cancelSearch();
    final id = _nextId++;
    _activeSearch = id;
    final controller = StreamController<SearchEvent>(
      onCancel: () {
        if (_searches.remove(id) != null && !_closed) _send.send(['cancel', id]);
      },
    );
    _searches[id] = controller;
    if (!_closed) _send.send(['search', id, query]);
    return controller.stream;
  }

  void cancelSearch() {
    final id = _activeSearch;
    if (id == null) return;
    _activeSearch = null;
    final c = _searches.remove(id);
    if (c != null) {
      if (!_closed) _send.send(['cancel', id]);
      c.close();
    }
  }

  /// Plain text of [page] (empty for scanned pages or on failure).
  Future<String> pageText(int page) {
    if (_closed) return Future.value('');
    final id = _nextId++;
    final c = Completer<String>();
    _texts[id] = c;
    _send.send(['text', id, page]);
    return c.future;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _send.send(['close']);
    for (final c in _searches.values) {
      c.close();
    }
    _searches.clear();
    for (final c in _texts.values) {
      if (!c.isCompleted) c.complete('');
    }
    _texts.clear();
    _inbox.close();
    // Give the isolate a moment to free the document, then make sure.
    Timer(const Duration(seconds: 2), () => _isolate.kill(priority: Isolate.immediate));
  }
}

Future<void> _workerMain(List<Object> args) async {
  final out = args[0] as SendPort;
  final bytes = (args[1] as TransferableTypedData).materialize().asUint8List();
  sf.PdfDocument? doc;
  try {
    doc = sf.PdfDocument(inputBytes: bytes);
  } catch (_) {
    out.send('failed');
    return;
  }
  final inbox = ReceivePort();
  out.send(inbox.sendPort);

  final document = doc;
  final extractor = sf.PdfTextExtractor(document);
  final count = document.pages.count;
  final plain = <int, String>{};
  final normalized = <int, String>{};
  int? active;

  String plainText(int page) => plain[page] ??= () {
    try {
      return extractor.extractText(startPageIndex: page);
    } catch (_) {
      return '';
    }
  }();

  String searchable(int page) => normalized[page] ??= normalizeForSearch(plainText(page));

  Future<void> runSearch(int id, String query) async {
    final needle = normalizeForSearch(query);
    var anyText = false;
    for (var page = 0; page < count; page++) {
      // Let "cancel" and new requests in between pages.
      await Future<void>.delayed(Duration.zero);
      if (active != id) return;
      final text = searchable(page);
      if (text.isNotEmpty) anyText = true;
      final flat = <double>[];
      if (needle.isNotEmpty && text.contains(needle)) {
        try {
          for (final m in extractor.findText([query.trim()], startPageIndex: page)) {
            final b = m.bounds;
            flat.addAll([b.left, b.top, b.width, b.height]);
          }
        } catch (_) {}
      }
      // Report progress at least every 10 pages even without matches.
      if (flat.isNotEmpty || page % 10 == 9 || page == count - 1) {
        out.send(['hits', id, page, page + 1, count, flat]);
      }
    }
    if (active == id) {
      out.send(['done', id, anyText]);
      active = null;
    }
  }

  await for (final msg in inbox) {
    if (msg is! List || msg.isEmpty) continue;
    switch (msg[0]) {
      case 'search':
        final id = msg[1] as int;
        active = id;
        unawaited(runSearch(id, msg[2] as String).catchError((Object _) {
          out.send(['error', id]);
        }));
      case 'cancel':
        if (active == msg[1]) active = null;
      case 'text':
        final id = msg[1] as int;
        final page = msg[2] as int;
        final text = page >= 0 && page < count ? plainText(page) : '';
        out.send(['text', id, text]);
      case 'close':
        active = null;
        inbox.close();
        document.dispose();
        Isolate.exit();
    }
  }
}
