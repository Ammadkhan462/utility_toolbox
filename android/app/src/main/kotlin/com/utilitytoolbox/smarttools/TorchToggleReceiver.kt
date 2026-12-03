package com.utilitytoolbox.smarttools

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.Toast

/// Flashlight button on the Quick actions widget: toggles the flash LED
/// without opening the app. When the flash can't be used (another app holds
/// the camera), it says so and opens the Flashlight tool, which falls back to
/// a bright screen light.
class TorchToggleReceiver : BroadcastReceiver() {

    companion object {
        const val ACTION_TOGGLE = "com.utilitytoolbox.smarttools.ACTION_TOGGLE_TORCH"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_TOGGLE) return
        val app = context.applicationContext
        val pending = goAsync()
        TorchController.toggle(app) { result ->
            try {
                if (result == TorchController.Result.BUSY || result == TorchController.Result.NO_FLASH) {
                    openFlashlightTool(app)
                } else {
                    // The callback normally redraws; this covers a missed one.
                    QuickActionsWidgetProvider.updateAll(app)
                }
            } finally {
                pending.finish()
            }
        }
    }

    private fun openFlashlightTool(context: Context) {
        Toast.makeText(context, R.string.qa_torch_unavailable, Toast.LENGTH_LONG).show()
        try {
            context.startActivity(
                Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse("utilitytoolbox://tool/flashlight"),
                    context,
                    MainActivity::class.java,
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Exception) {
            // Background activity start refused; the toast still explains.
        }
    }
}
