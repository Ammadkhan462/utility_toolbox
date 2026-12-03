import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:utility_toolbox/features/doc_scanner/logic/scan_logic.dart';
import 'package:utility_toolbox/features/doc_scanner/services/scan_pdf_builder.dart';
import 'package:utility_toolbox/features/ocr/providers/ocr_providers.dart' show OcrScriptPrefs;
import 'package:utility_toolbox/features/ocr/services/ocr_service.dart';

/// On-device text recognition for the searchable-PDF layer (ML Kit via
/// Google Play services). Never throws: a page it can't read simply gets no
/// text, and after a timeout or a missing model it stops trying so saving
/// stays quick.
class ScanOcr {
  ScanOcr({required this.languageCode});

  /// App language, used to pick the recognizer when the user never chose
  /// one in the Image to Text tool.
  final String languageCode;

  final OcrService _service = OcrService();
  bool _configured = false;

  /// True once recognition proved unavailable on this phone.
  bool broken = false;

  static TextRecognitionScript scriptForLanguage(String code) => switch (code) {
    'hi' || 'mr' || 'ne' => TextRecognitionScript.devanagiri,
    'zh' => TextRecognitionScript.chinese,
    'ja' => TextRecognitionScript.japanese,
    'ko' => TextRecognitionScript.korean,
    _ => TextRecognitionScript.latin,
  };

  Future<List<ScanTextLine>> recognize(String imagePath) async {
    if (broken) return const [];
    try {
      if (!_configured) {
        _configured = true;
        _service.setScript(await OcrScriptPrefs.load() ?? scriptForLanguage(languageCode));
      }
      final result = await _service.recognizeDetailed(imagePath);
      return [
        for (final block in result.blocks)
          for (final line in block.lines)
            if (line.text.trim().isNotEmpty)
              ScanTextLine(line.text, NormBox(line.rect.left, line.rect.top, line.rect.width, line.rect.height)),
      ];
    } on OcrTimeoutException {
      broken = true;
    } on PlatformException catch (e) {
      debugPrint('Scan OCR unavailable: ${e.code} ${e.message}');
      broken = true;
    } catch (e) {
      debugPrint('Scan OCR failed for one page: $e');
    }
    return const [];
  }

  Future<void> dispose() => _service.dispose();
}
