import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';

/// Why a document could not be opened.
enum ReaderOpenProblem { missing, invalid, needsPassword, wrongPassword }

class ReaderOpenException implements Exception {
  const ReaderOpenException(this.problem);

  final ReaderOpenProblem problem;

  @override
  String toString() => 'ReaderOpenException($problem)';
}

/// A PDF ready to render: plain (decrypted) bytes plus page geometry.
class ReaderDocument {
  const ReaderDocument({required this.bytes, required this.pages, required this.encrypted});

  /// Decrypted bytes for password-protected files; never written to disk.
  final Uint8List bytes;
  final List<ReaderPageGeom> pages;

  /// The file on disk needs a password.
  final bool encrypted;

  int get pageCount => pages.length;
}

/// Reads and parses PDFs for the reader. Parsing and decryption run in a
/// background isolate so even large files never block the UI.
class ReaderDocumentLoader {
  const ReaderDocumentLoader();

  Future<Uint8List> readBytes(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) throw const ReaderOpenException(ReaderOpenProblem.missing);
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) throw const ReaderOpenException(ReaderOpenProblem.invalid);
      return bytes;
    } on ReaderOpenException {
      rethrow;
    } catch (_) {
      throw const ReaderOpenException(ReaderOpenProblem.missing);
    }
  }

  /// Throws [ReaderOpenException] with [ReaderOpenProblem.needsPassword]
  /// for protected files (call [unlock] next) or `invalid` for anything that
  /// isn't a readable PDF.
  Future<ReaderDocument> open(Uint8List bytes) async {
    final _Inspected result;
    try {
      result = await compute(_inspect, (bytes: bytes, password: null));
    } catch (_) {
      throw const ReaderOpenException(ReaderOpenProblem.invalid);
    }
    return _toDocument(result, bytes, encrypted: false, passwordGiven: false);
  }

  /// Opens a protected file with [password] and returns decrypted bytes.
  Future<ReaderDocument> unlock(Uint8List bytes, String password) async {
    final _Inspected result;
    try {
      result = await compute(_inspect, (bytes: bytes, password: password));
    } catch (_) {
      throw const ReaderOpenException(ReaderOpenProblem.invalid);
    }
    return _toDocument(result, bytes, encrypted: true, passwordGiven: true);
  }

  ReaderDocument _toDocument(
    _Inspected result,
    Uint8List original, {
    required bool encrypted,
    required bool passwordGiven,
  }) {
    if (result.needsPassword) {
      throw ReaderOpenException(
        passwordGiven ? ReaderOpenProblem.wrongPassword : ReaderOpenProblem.needsPassword,
      );
    }
    if (result.pages.isEmpty) throw const ReaderOpenException(ReaderOpenProblem.invalid);
    final pages = <ReaderPageGeom>[
      for (var i = 0; i + 2 < result.pages.length; i += 3)
        ReaderPageGeom(result.pages[i], result.pages[i + 1], result.pages[i + 2].toInt()),
    ];
    return ReaderDocument(
      bytes: result.decrypted ?? original,
      pages: pages,
      encrypted: encrypted,
    );
  }
}

/// Flat page list [w, h, turns, w, h, turns, ...] keeps the isolate result
/// cheap to send back.
typedef _Inspected = ({bool needsPassword, List<double> pages, Uint8List? decrypted});

bool _isPasswordError(Object e) => '$e'.toLowerCase().contains('password');

Future<_Inspected> _inspect(({Uint8List bytes, String? password}) args) async {
  sf.PdfDocument doc;
  try {
    doc = args.password == null
        ? sf.PdfDocument(inputBytes: args.bytes)
        : sf.PdfDocument(inputBytes: args.bytes, password: args.password);
  } catch (e) {
    if (_isPasswordError(e)) return (needsPassword: true, pages: const <double>[], decrypted: null);
    rethrow;
  }
  try {
    final pages = <double>[];
    final count = doc.pages.count;
    for (var i = 0; i < count; i++) {
      final page = doc.pages[i];
      final size = page.size;
      pages
        ..add(size.width)
        ..add(size.height)
        ..add(page.rotation.index.toDouble());
    }
    Uint8List? decrypted;
    if (args.password != null) {
      // The Android renderer can't open encrypted files: hand it a copy
      // with the password removed. It only ever lives in memory.
      doc.security
        ..userPassword = ''
        ..ownerPassword = '';
      decrypted = Uint8List.fromList(await doc.save());
    }
    return (needsPassword: false, pages: pages, decrypted: decrypted);
  } finally {
    doc.dispose();
  }
}
