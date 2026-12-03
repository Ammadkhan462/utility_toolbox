package com.utilitytoolbox.smarttools

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.hardware.camera2.CameraManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/// Quick Settings "Flashlight" tile. Mirrors the real torch state (also when
/// the system flashlight or another app changes it) and toggles the flash
/// directly. Unavailable on phones without a flash; if the flash is busy it
/// opens the Flashlight tool, which can light up the screen instead.
class TorchTileService : TileService() {

    private var callback: CameraManager.TorchCallback? = null

    override fun onStartListening() {
        super.onStartListening()
        val id = TorchController.cameraId(this)
        if (id != null && callback == null) {
            TorchController.startTracking(this)
            val cb = object : CameraManager.TorchCallback() {
                override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                    if (cameraId != id) return
                    TorchController.record(this@TorchTileService, enabled)
                    refresh()
                }

                override fun onTorchModeUnavailable(cameraId: String) {
                    if (cameraId != id) return
                    TorchController.record(this@TorchTileService, false)
                    refresh()
                }
            }
            try {
                (getSystemService(Context.CAMERA_SERVICE) as CameraManager)
                    .registerTorchCallback(cb, Handler(Looper.getMainLooper()))
                callback = cb
            } catch (_: Exception) {
                // Fall back to the last known state below.
            }
        }
        refresh()
    }

    override fun onStopListening() {
        callback?.let {
            try {
                (getSystemService(Context.CAMERA_SERVICE) as CameraManager).unregisterTorchCallback(it)
            } catch (_: Exception) {
            }
        }
        callback = null
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        if (!TorchController.hasFlash(this)) return
        val result = TorchController.setTorch(this, !TorchController.isOn(this))
        if (result == TorchController.Result.BUSY) {
            openFlashlightTool()
        } else {
            refresh()
        }
    }

    private fun refresh() {
        val tile = qsTile ?: return
        tile.label = getString(R.string.qa_flashlight)
        if (!TorchController.hasFlash(this)) {
            tile.state = Tile.STATE_UNAVAILABLE
            tile.icon = Icon.createWithResource(this, R.drawable.ic_qa_flashlight_off)
            if (Build.VERSION.SDK_INT >= 29) tile.subtitle = null
            tile.updateTile()
            return
        }
        val on = TorchController.isOn(this)
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(
            this,
            if (on) R.drawable.ic_qa_flashlight else R.drawable.ic_qa_flashlight_off,
        )
        val stateText = getString(if (on) R.string.qa_state_on else R.string.qa_state_off)
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = stateText
        if (Build.VERSION.SDK_INT >= 30) tile.stateDescription = stateText
        tile.updateTile()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun openFlashlightTool() {
        val launch = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("utilitytoolbox://tool/flashlight"),
            this,
            MainActivity::class.java,
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        val open = {
            if (Build.VERSION.SDK_INT >= 34) {
                val pending = PendingIntent.getActivity(
                    this,
                    0,
                    launch,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                startActivityAndCollapse(pending)
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(launch)
            }
        }
        if (isLocked) unlockAndRun { open() } else open()
    }
}
