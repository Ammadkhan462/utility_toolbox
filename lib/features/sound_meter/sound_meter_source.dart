import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Why the microphone stream stopped (see SoundMeterChannel.kt).
enum MicError { permission, busy, unavailable }

/// Microphone levels from SoundMeterChannel.kt: one dBFS value per 100 ms
/// while listened to. Cancelling the subscription stops and releases the
/// recorder, so pausing the meter really turns the mic off.
class SoundMeterSource {
  const SoundMeterSource();

  static const _events = EventChannel('utility_toolbox/sound_meter');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// Raw dBFS levels. Errors arrive as [MicError].
  Stream<double> levels() {
    if (!supported) return Stream.error(MicError.unavailable);
    return _events.receiveBroadcastStream().map((e) => (e as num).toDouble()).handleError(
      (Object e) => throw _mapError(e),
      test: (e) => e is! MicError,
    );
  }

  static MicError _mapError(Object e) {
    if (e is PlatformException) {
      return switch (e.code) {
        'permission' => MicError.permission,
        'busy' => MicError.busy,
        _ => MicError.unavailable,
      };
    }
    return MicError.unavailable;
  }
}
