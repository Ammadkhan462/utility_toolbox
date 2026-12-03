import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:utility_toolbox/features/camera_translate/camera_translate_logic.dart';

/// Why a Camera Translate run stopped; the screen shows a message for each.
enum CameraTranslateFailure {
  openFailed,
  readerNotReady,
  readTimeout,
  downloadFailed,
  translateFailed,
}

class CameraTranslateException implements Exception {
  const CameraTranslateException(this.failure);

  final CameraTranslateFailure failure;

  @override
  String toString() => 'CameraTranslateException($failure)';
}

/// The photo after downscaling and EXIF rotation: an upright JPEG on disk
/// (what the text reader sees), the decoded image (what is drawn), and its
/// pixels (for sampling box colours). All three share one pixel grid, so
/// OCR coordinates can be used directly for drawing.
class PreparedPhoto {
  PreparedPhoto({required this.path, required this.image, required this.rgba});

  final String path;
  final ui.Image image;
  final Uint8List? rgba;

  int get width => image.width;
  int get height => image.height;

  void dispose() => image.dispose();
}

class RecognizedPage {
  const RecognizedPage(this.blocks, this.script);

  final List<OcrBlockData> blocks;
  final OcrScript script;
}

/// On-device pipeline: photo preparation, text recognition (ML Kit, per
/// script) and translation (ML Kit on-device models, downloaded once per
/// language — the same models the Translator tool uses).
class CameraTranslateEngine {
  /// Long side of the working image. Enough for menu-sized text, small
  /// enough for low-end phones (≈ 11 MB of pixels at 1920 × 1440).
  static const maxLongSide = 1920;
  static const _readTimeout = Duration(seconds: 20);

  final _recognizers = <OcrScript, TextRecognizer>{};
  final _translators = <String, OnDeviceTranslator>{};
  final _models = OnDeviceTranslatorModelManager();

  // ── Photo ──────────────────────────────────────────────────────────────

  Future<PreparedPhoto> prepare(String sourcePath, Directory workDir) async {
    Uint8List? bytes;
    try {
      bytes = await _downscale(sourcePath);
    } catch (e) {
      debugPrint('Camera translate: native downscale failed: $e');
    }
    try {
      bytes ??= await _decodeFallback(sourcePath);
      final image = await _decode(bytes);
      final file = File(p.join(workDir.path, 'photo_${DateTime.now().millisecondsSinceEpoch}.jpg'));
      await file.writeAsBytes(bytes, flush: true);
      Uint8List? rgba;
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        rgba = data?.buffer.asUint8List();
      } catch (e) {
        debugPrint('Camera translate: pixel read failed: $e');
      }
      return PreparedPhoto(path: file.path, image: image, rgba: rgba);
    } catch (e) {
      debugPrint('Camera translate: could not open $sourcePath: $e');
      throw const CameraTranslateException(CameraTranslateFailure.openFailed);
    }
  }

  /// Native, EXIF-aware decode + downscale to a JPEG (handles HEIC and
  /// 50 MP photos without loading them whole into memory).
  static Future<Uint8List?> _downscale(String path) async {
    var minSide = maxLongSide;
    var sample = 1;
    final size = await _encodedSize(path);
    if (size != null) {
      final long = math.max(size.width, size.height);
      final short = math.min(size.width, size.height);
      final scale = math.min(1.0, maxLongSide / long);
      minSide = math.max(1, (short * scale).round());
      while (short ~/ (sample * 2) >= minSide) {
        sample *= 2;
      }
    }
    // The plugin scales so the SHORT side reaches minWidth/minHeight, so a
    // square budget equal to the wanted short side caps the long side too,
    // whichever way the EXIF rotation turns the photo.
    final out = await FlutterImageCompress.compressWithFile(
      path,
      minWidth: minSide,
      minHeight: minSide,
      inSampleSize: sample,
      quality: 92,
      format: CompressFormat.jpeg,
      keepExif: false,
    );
    return (out == null || out.isEmpty) ? null : out;
  }

  static Future<({int width, int height})?> _encodedSize(String path) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final size = (width: descriptor.width, height: descriptor.height);
      descriptor.dispose();
      buffer.dispose();
      return size;
    } catch (_) {
      return null;
    }
  }

  /// Flutter's own decoder (applies EXIF orientation) for files the native
  /// path can't read; re-encoded as PNG so the text reader gets a clean file.
  static Future<Uint8List> _decodeFallback(String path) async {
    final size = await _encodedSize(path);
    int? tw, th;
    if (size != null && math.max(size.width, size.height) > maxLongSide) {
      final s = maxLongSide / math.max(size.width, size.height);
      tw = (size.width * s).round();
      th = (size.height * s).round();
    }
    final codec = await ui.instantiateImageCodec(
      await File(path).readAsBytes(),
      targetWidth: tw,
      targetHeight: th,
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (png == null) throw StateError('PNG encode failed');
        return png.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  // ── Text recognition ───────────────────────────────────────────────────

  /// Reads the text with [script], or — when [script] is null ("Detect
  /// language") — tries the scripts in [autoOrder] and keeps the best read.
  Future<RecognizedPage> recognize(
    String path, {
    OcrScript? script,
    List<OcrScript> autoOrder = OcrScript.values,
  }) async {
    final input = InputImage.fromFilePath(path);
    if (script != null) return RecognizedPage(await _read(script, input), script);

    RecognizedPage? best;
    var bestScore = -1.0;
    CameraTranslateException? firstError;
    for (final s in autoOrder) {
      List<OcrBlockData> blocks;
      try {
        blocks = await _read(s, input);
      } on CameraTranslateException catch (e) {
        // A non-Latin reader that Play services hasn't downloaded yet is
        // simply skipped in auto mode.
        firstError ??= e;
        continue;
      }
      final lines = [for (final b in blocks) ...b.lines];
      final score = recognitionScore(lines);
      // Other readers also read Latin text, so only switch when clearly better.
      if (best == null || score > bestScore * 1.1) {
        best = RecognizedPage(blocks, s);
        bestScore = score;
      }
      if (best.script == s && isConfidentRead(lines)) break;
    }
    if (best == null) throw firstError ?? const CameraTranslateException(CameraTranslateFailure.readerNotReady);
    return best;
  }

  Future<List<OcrBlockData>> _read(OcrScript script, InputImage input) async {
    final recognizer = _recognizers[script] ??= TextRecognizer(script: _mlkitScript(script));
    final RecognizedText result;
    try {
      result = await recognizer.processImage(input).timeout(_readTimeout);
    } on TimeoutException {
      // Drop the possibly wedged instance so the next try starts fresh.
      _recognizers.remove(script)?.close().ignore();
      throw const CameraTranslateException(CameraTranslateFailure.readTimeout);
    } on PlatformException catch (e) {
      debugPrint('Camera translate: text recognition failed: ${e.code} ${e.message}');
      final text = '${e.code} ${e.message} ${e.details}'.toLowerCase();
      if (text.contains('download') || text.contains('module') || text.contains('waiting') ||
          text.contains('unavailable')) {
        throw const CameraTranslateException(CameraTranslateFailure.readerNotReady);
      }
      throw const CameraTranslateException(CameraTranslateFailure.translateFailed);
    }
    return [
      for (final b in result.blocks)
        OcrBlockData(
          quad: TextQuad.fromCorners(_points(b.cornerPoints), b.boundingBox),
          language: b.recognizedLanguages.isEmpty ? null : b.recognizedLanguages.first,
          lines: [
            for (final l in b.lines)
              OcrLineData(
                text: l.text,
                quad: TextQuad.fromCorners(_points(l.cornerPoints), l.boundingBox),
                language: l.recognizedLanguages.isEmpty ? null : l.recognizedLanguages.first,
                confidence: l.confidence,
              ),
          ],
        ),
    ];
  }

  static List<ui.Offset> _points(List<math.Point<int>> pts) =>
      [for (final pt in pts) ui.Offset(pt.x.toDouble(), pt.y.toDouble())];

  static TextRecognitionScript _mlkitScript(OcrScript s) => switch (s) {
    OcrScript.latin => TextRecognitionScript.latin,
    OcrScript.devanagari => TextRecognitionScript.devanagiri,
    OcrScript.chinese => TextRecognitionScript.chinese,
    OcrScript.japanese => TextRecognitionScript.japanese,
    OcrScript.korean => TextRecognitionScript.korean,
  };

  // ── Translation ────────────────────────────────────────────────────────

  static TranslateLanguage? languageFor(String code) {
    for (final l in TranslateLanguage.values) {
      if (l.bcpCode == code) return l;
    }
    return null;
  }

  static Set<String> get supportedCodes => {for (final l in TranslateLanguage.values) l.bcpCode};

  Future<bool> isModelReady(String code) async {
    try {
      return await _models.isModelDownloaded(code);
    } catch (_) {
      return false;
    }
  }

  /// Downloads a language model (≈ 30 MB, once). Mobile data is allowed:
  /// with ML Kit's Wi-Fi-only default the download would wait forever.
  Future<void> download(String code) async {
    bool ok;
    try {
      ok = await _models.downloadModel(code, isWifiRequired: false);
    } catch (e) {
      debugPrint('Camera translate: model download failed: $e');
      ok = false;
    }
    if (!ok) throw const CameraTranslateException(CameraTranslateFailure.downloadFailed);
  }

  Future<String> translate(String text, String from, String to) async {
    final source = languageFor(from), target = languageFor(to);
    if (source == null || target == null) {
      throw const CameraTranslateException(CameraTranslateFailure.translateFailed);
    }
    final translator = _translators['$from>$to'] ??=
        OnDeviceTranslator(sourceLanguage: source, targetLanguage: target);
    try {
      return await translator.translateText(text);
    } catch (e) {
      debugPrint('Camera translate: translation failed: $e');
      throw const CameraTranslateException(CameraTranslateFailure.translateFailed);
    }
  }

  void dispose() {
    for (final r in _recognizers.values) {
      r.close().ignore();
    }
    _recognizers.clear();
    for (final t in _translators.values) {
      t.close().ignore();
    }
    _translators.clear();
  }
}

/// Remembers the language choices between visits.
class CameraTranslatePrefs {
  static const _sourceKey = 'camera_translate_source';
  static const _targetKey = 'camera_translate_target';

  /// "Detect language" in the source picker.
  static const auto = 'auto';

  static Future<({String? source, String? target})> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (source: prefs.getString(_sourceKey), target: prefs.getString(_targetKey));
    } catch (_) {
      return (source: null, target: null);
    }
  }

  static Future<void> save({required String source, required String target}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sourceKey, source);
      await prefs.setString(_targetKey, target);
    } catch (_) {}
  }
}
