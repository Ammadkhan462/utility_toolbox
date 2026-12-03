import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the screen from turning off while a live tool (Sound Meter,
/// Magnifier) is in use. Backed by FLAG_KEEP_SCREEN_ON on the activity window
/// (SoundMeterChannel.kt), so it only lasts while the app is on screen and
/// needs no permission. No-op off Android.
class KeepAwake {
  KeepAwake._();

  static const _channel = MethodChannel('utility_toolbox/keep_awake');

  static bool _on = false;

  static Future<void> set(bool on) async {
    if (on == _on || kIsWeb || !Platform.isAndroid) return;
    _on = on;
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {'on': on});
    } on PlatformException catch (e) {
      debugPrint('setKeepScreenOn failed: $e');
    } on MissingPluginException {
      // Engine without the channel (tests); nothing to do.
    }
  }
}
