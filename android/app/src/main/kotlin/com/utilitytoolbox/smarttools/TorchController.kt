package com.utilitytoolbox.smarttools

import android.content.ComponentName
import android.content.Context
import android.content.SharedPreferences
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.service.quicksettings.TileService

/// Shared flash-LED control for the Quick actions widget and the Flashlight
/// Quick Settings tile.
///
/// CameraManager.setTorchMode needs no CAMERA permission and works whenever
/// no app has the camera open. The real torch state is tracked with a
/// [CameraManager.TorchCallback] (it also reports changes made by the system
/// flashlight tile or another app) and the last known state is persisted so
/// a widget rebuilt in a fresh process still draws the right on/off button.
///
/// The camera service switches the torch off when the process that turned it
/// on dies, so a persisted "on" only counts if it was written by this same
/// process (see [isOn]).
object TorchController {

    enum class Result { ON, OFF, NO_FLASH, BUSY }

    private const val PREFS = "quick_actions_torch"
    private const val KEY_ON = "on"
    private const val KEY_PID = "pid"

    private val main = Handler(Looper.getMainLooper())

    @Volatile private var idResolved = false
    @Volatile private var cachedId: String? = null

    /// Real torch state reported by the callback in this process, if any.
    @Volatile private var liveState: Boolean? = null
    private var tracking: CameraManager.TorchCallback? = null

    private fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun manager(context: Context): CameraManager? =
        context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager

    /// Id of the camera whose flash we drive: the back camera's if it has
    /// one, otherwise any camera with a flash. Null when the phone has none.
    fun cameraId(context: Context): String? {
        if (idResolved) return cachedId
        val id = try {
            val m = manager(context) ?: return null
            m.cameraIdList.firstOrNull { id ->
                val c = m.getCameraCharacteristics(id)
                c.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true &&
                    c.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
            } ?: m.cameraIdList.firstOrNull { id ->
                m.getCameraCharacteristics(id).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
        } catch (_: Exception) {
            null
        }
        cachedId = id
        idResolved = true
        return id
    }

    fun hasFlash(context: Context): Boolean = cameraId(context) != null

    /// Best known torch state: live callback state if tracking, otherwise
    /// the persisted state, but only if this process turned the torch on.
    fun isOn(context: Context): Boolean {
        liveState?.let { return it }
        val p = prefs(context)
        return p.getBoolean(KEY_ON, false) && p.getInt(KEY_PID, -1) == Process.myPid()
    }

    /// Starts following the real torch state for the life of this process.
    /// Safe to call often; only the first call registers.
    fun startTracking(context: Context) {
        val app = context.applicationContext
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { startTracking(app) }
            return
        }
        if (tracking != null) return
        val id = cameraId(app) ?: return
        val callback = object : CameraManager.TorchCallback() {
            override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                if (cameraId == id) record(app, enabled)
            }

            override fun onTorchModeUnavailable(cameraId: String) {
                // The camera was opened by an app: the torch is off.
                if (cameraId == id) record(app, false)
            }
        }
        try {
            manager(app)?.registerTorchCallback(callback, main)
            tracking = callback
        } catch (_: Exception) {
            // No camera service: the persisted state is the best we have.
        }
    }

    /// Saves a newly observed state and redraws the widget and tile if it
    /// changed.
    fun record(context: Context, on: Boolean) {
        val app = context.applicationContext
        val changed = liveState != on
        liveState = on
        prefs(app).edit()
            .putBoolean(KEY_ON, on)
            .putInt(KEY_PID, Process.myPid())
            .apply()
        if (changed) notifyChanged(app)
    }

    private fun notifyChanged(context: Context) {
        QuickActionsWidgetProvider.updateAll(context)
        try {
            TileService.requestListeningState(
                context,
                ComponentName(context, TorchTileService::class.java),
            )
        } catch (_: Exception) {
            // Tile not added or the system refused; it refreshes when shown.
        }
    }

    /// Turns the torch on or off right away.
    fun setTorch(context: Context, on: Boolean): Result {
        val id = cameraId(context) ?: return Result.NO_FLASH
        return try {
            val m = manager(context) ?: return Result.NO_FLASH
            m.setTorchMode(id, on)
            record(context, on)
            if (on) Result.ON else Result.OFF
        } catch (_: Exception) {
            // CameraAccessException: another app holds the camera (or it is
            // disabled by policy). Treat any failure as "busy".
            if (on) record(context, false)
            Result.BUSY
        }
    }

    /// Flips the torch. When this process has not heard the real state yet
    /// (fresh process), waits a moment for the callback's first report so a
    /// torch turned on elsewhere is switched off rather than "on" again.
    /// [done] runs on the main thread.
    fun toggle(context: Context, done: (Result) -> Unit) {
        val app = context.applicationContext
        startTracking(app)
        val delay = if (liveState == null && hasFlash(app)) 250L else 0L
        main.postDelayed({ done(setTorch(app, !isOn(app))) }, delay)
    }
}
