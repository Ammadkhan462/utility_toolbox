import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:utility_toolbox/features/pdf_reader/logic/reader_logic.dart';

/// Reads text aloud with the phone's own text-to-speech engine (offline when
/// the voice is installed). Speaks in chunks so long pages work on Android,
/// and can be stopped at any time.
class ReadAloud {
  final FlutterTts _tts = FlutterTts();
  bool _initialised = false;
  int _session = 0;
  List<String>? _languages;

  Future<void> _init() async {
    if (_initialised) return;
    _initialised = true;
    try {
      await _tts.awaitSpeakCompletion(true);
      await _tts.setSpeechRate(0.48);
    } catch (e) {
      debugPrint('TTS init failed: $e');
    }
  }

  Future<void> _setLanguage(String code) async {
    try {
      _languages ??= ((await _tts.getLanguages) as List?)?.map((e) => '$e').toList() ?? const [];
      final want = code.toLowerCase();
      final langs = _languages!;
      final match = langs.firstWhere(
        (l) => l.toLowerCase().replaceAll('_', '-').split('-').first == want,
        orElse: () => '',
      );
      if (match.isNotEmpty) await _tts.setLanguage(match);
    } catch (e) {
      debugPrint('TTS language failed: $e');
    }
  }

  /// Speaks [text] to the end. Returns false when it was stopped or the
  /// engine failed, true when everything was spoken.
  Future<bool> speak(String text, String languageCode) async {
    final session = ++_session;
    await _init();
    await _setLanguage(languageCode);
    for (final chunk in chunkForSpeech(text)) {
      if (session != _session) return false;
      try {
        final result = await _tts.speak(chunk);
        if (result != 1 && result != true) return false;
      } catch (e) {
        debugPrint('TTS speak failed: $e');
        return false;
      }
    }
    return session == _session;
  }

  Future<void> stop() async {
    _session++;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void dispose() {
    stop();
  }
}
