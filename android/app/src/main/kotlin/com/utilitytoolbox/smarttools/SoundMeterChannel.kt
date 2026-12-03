package com.utilitytoolbox.smarttools

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.view.WindowManager
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/// Native side of the Sound Meter tool (and the shared "keep screen on"
/// switch used by the Sound Meter and the Magnifier).
///
///  * EventChannel `utility_toolbox/sound_meter` – while Dart listens, records
///    16 kHz mono PCM16 with [AudioRecord] on a background thread and emits one
///    Double every 100 ms: the block's level in dBFS, 20·log10(rms / 32767)
///    after removing DC offset, floored at -100 (exact digital silence).
///    Nothing is stored. Errors: "permission", "unavailable", "busy".
///    The recorder is stopped and released when the stream is cancelled, and
///    also while the activity is in the background (resumed when it returns,
///    if Dart is still listening).
///  * MethodChannel `utility_toolbox/keep_awake` – `setKeepScreenOn(on)` sets
///    or clears FLAG_KEEP_SCREEN_ON on this activity's window.
class SoundMeterChannel private constructor(
    private val activity: Activity,
) : EventChannel.StreamHandler, Application.ActivityLifecycleCallbacks {

    companion object {
        private const val EVENTS = "utility_toolbox/sound_meter"
        private const val KEEP_AWAKE = "utility_toolbox/keep_awake"
        private const val SAMPLE_RATE = 16000
        private const val BLOCK = SAMPLE_RATE / 10 // 100 ms
        private const val FULL_SCALE = 32767.0
        private const val FLOOR_DBFS = -100.0

        fun register(messenger: BinaryMessenger, activity: Activity) {
            val handler = SoundMeterChannel(activity)
            EventChannel(messenger, EVENTS).setStreamHandler(handler)
            MethodChannel(messenger, KEEP_AWAKE).setMethodCallHandler { call, result ->
                when (call.method) {
                    "setKeepScreenOn" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        if (on) {
                            activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
            activity.application.registerActivityLifecycleCallbacks(handler)
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var recorder: Recorder? = null
    private var foreground = true

    // Bumped on every start/stop so late posts from an old thread are dropped.
    private var generation = 0

    // ── EventChannel ──────────────────────────────────────────────────────

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (!hasPermission()) {
            events.error("permission", "RECORD_AUDIO not granted", null)
            return
        }
        sink = events
        if (foreground) startRecorder()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        stopRecorder()
    }

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    // The thread that was asked to stop last; a new recorder waits for it to
    // release the microphone before opening its own.
    private var lastStopped: Recorder? = null

    private fun startRecorder() {
        if (recorder != null) return
        generation++
        val thread = Recorder(generation, lastStopped)
        recorder = thread
        thread.start()
    }

    private fun stopRecorder() {
        generation++
        recorder?.let {
            it.running = false
            lastStopped = it
        }
        recorder = null
    }

    private fun emit(gen: Int, dbfs: Double) {
        main.post { if (gen == generation) sink?.success(dbfs) }
    }

    private fun fail(gen: Int, code: String, message: String) {
        main.post {
            if (gen != generation) return@post
            lastStopped = recorder
            recorder = null
            sink?.error(code, message, null)
        }
    }

    // ── Activity lifecycle: never keep the mic open in the background ─────

    override fun onActivityStarted(a: Activity) {
        if (a !== activity) return
        foreground = true
        if (sink != null && hasPermission()) startRecorder()
    }

    override fun onActivityStopped(a: Activity) {
        if (a !== activity) return
        foreground = false
        stopRecorder()
    }

    override fun onActivityDestroyed(a: Activity) {
        if (a !== activity) return
        sink = null
        stopRecorder()
        activity.application.unregisterActivityLifecycleCallbacks(this)
    }

    override fun onActivityCreated(a: Activity, savedInstanceState: Bundle?) {}
    override fun onActivityResumed(a: Activity) {}
    override fun onActivityPaused(a: Activity) {}
    override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}

    // ── Recording thread ──────────────────────────────────────────────────

    private inner class Recorder(
        private val gen: Int,
        private val waitFor: Recorder?,
    ) : Thread("SoundMeter") {
        @Volatile
        var running = true

        override fun run() {
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            // Let a previous recorder finish its last read and release the mic.
            try {
                waitFor?.join(500)
            } catch (_: InterruptedException) {
            }
            if (!running) return

            val record = open() ?: return
            try {
                record.startRecording()
                if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    fail(gen, "busy", "Microphone is in use by another app")
                    return
                }
                val buffer = ShortArray(BLOCK)
                while (running) {
                    var filled = 0
                    while (running && filled < BLOCK) {
                        val n = record.read(buffer, filled, BLOCK - filled)
                        if (n < 0) {
                            fail(gen, "unavailable", "AudioRecord.read failed: $n")
                            return
                        }
                        filled += n
                    }
                    if (running && filled > 0) emit(gen, dbfs(buffer, filled))
                }
            } catch (e: Exception) {
                fail(gen, "unavailable", e.message ?: e.toString())
            } finally {
                try {
                    record.stop()
                } catch (_: Exception) {
                }
                record.release()
            }
        }

        @SuppressLint("MissingPermission") // checked in onListen/onActivityStarted
        private fun open(): AudioRecord? {
            val minBuffer = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuffer <= 0) {
                fail(gen, "unavailable", "Unsupported audio format")
                return null
            }
            val size = max(minBuffer, BLOCK * 2 * 2)
            for (source in sources()) {
                val record = try {
                    AudioRecord(
                        source,
                        SAMPLE_RATE,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        size,
                    )
                } catch (e: SecurityException) {
                    fail(gen, "permission", e.message ?: "RECORD_AUDIO not granted")
                    return null
                } catch (_: Exception) {
                    null
                }
                if (record != null && record.state == AudioRecord.STATE_INITIALIZED) return record
                record?.release()
            }
            fail(gen, "unavailable", "No usable microphone")
            return null
        }

        /// Least processed source first: UNPROCESSED (no AGC/noise
        /// suppression) where supported, then VOICE_RECOGNITION (normally no
        /// AGC), then plain MIC.
        private fun sources(): List<Int> {
            val list = mutableListOf<Int>()
            val audio = activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audio?.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true") {
                list.add(MediaRecorder.AudioSource.UNPROCESSED)
            }
            list.add(MediaRecorder.AudioSource.VOICE_RECOGNITION)
            list.add(MediaRecorder.AudioSource.MIC)
            return list
        }
    }

    /// RMS level of [count] samples in dBFS, with the DC offset removed
    /// (some microphones sit slightly off zero). Mirrors `rmsOf`/`dbfsFromRms`
    /// in lib/features/sound_meter/sound_meter_math.dart.
    private fun dbfs(samples: ShortArray, count: Int): Double {
        var sum = 0.0
        for (i in 0 until count) sum += samples[i]
        val mean = sum / count
        var energy = 0.0
        for (i in 0 until count) {
            val d = samples[i] - mean
            energy += d * d
        }
        val rms = sqrt(energy / count)
        if (rms <= 0.0) return FLOOR_DBFS
        return max(FLOOR_DBFS, 20.0 * log10(rms / FULL_SCALE))
    }
}
