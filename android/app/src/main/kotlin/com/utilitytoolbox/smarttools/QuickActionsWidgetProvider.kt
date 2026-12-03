package com.utilitytoolbox.smarttools

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews

/// "Quick actions" home-screen widget: Scan document, Scan QR, Translate and
/// a Flashlight toggle on one brand-styled card.
///
/// The three tool buttons open MainActivity with the same
/// utilitytoolbox://tool/<toolId> deep link the launcher shortcuts use. The
/// flashlight button broadcasts to [TorchToggleReceiver], which switches the
/// flash LED without opening the app (or opens the Flashlight tool, with its
/// screen-light fallback, on phones without a flash).
///
/// Layout adapts to the widget's size: 2 buttons when narrow, icons only
/// when there is no room for labels, and a header plus larger buttons when
/// the widget is two rows tall. Android 12+ gets a size-mapped RemoteViews so
/// the launcher picks the right variant itself; older versions rebuild in
/// [onAppWidgetOptionsChanged].
class QuickActionsWidgetProvider : AppWidgetProvider() {

    /// What one size variant shows. Pure so it is easy to reason about.
    data class Variant(val buttons: Int, val labels: Boolean, val header: Boolean)

    companion object {
        private const val TOOL_DOC = "doc_scanner"
        private const val TOOL_QR = "qr_scanner"
        private const val TOOL_TRANSLATE = "translation"
        private const val TOOL_FLASHLIGHT = "flashlight"

        /// Widths/heights (dp) at which the layout changes; used as the
        /// Android 12+ size-map keys.
        private val WIDTHS = floatArrayOf(110f, 196f, 250f)
        private val HEIGHTS = floatArrayOf(40f, 64f, 120f)

        fun variantFor(widthDp: Float, heightDp: Float): Variant {
            val buttons = if (widthDp >= 196f) 4 else 2
            val perButton = widthDp / buttons
            val labels = heightDp >= 64f && perButton >= 54f
            val header = heightDp >= 120f
            return Variant(buttons, labels, header)
        }

        /// Redraws every placed instance (after the torch changes).
        fun updateAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = try {
                manager.getAppWidgetIds(ComponentName(context, QuickActionsWidgetProvider::class.java))
            } catch (_: Exception) {
                return
            }
            for (id in ids) update(context, manager, id)
        }

        private fun update(context: Context, manager: AppWidgetManager, id: Int) {
            try {
                manager.updateAppWidget(id, buildFor(context, manager, id))
            } catch (_: Exception) {
                // Launcher host gone mid-update; it asks again on next bind.
            }
        }

        private fun buildFor(context: Context, manager: AppWidgetManager, id: Int): RemoteViews {
            if (Build.VERSION.SDK_INT >= 31) {
                val map = LinkedHashMap<SizeF, RemoteViews>()
                for (w in WIDTHS) for (h in HEIGHTS) {
                    map[SizeF(w, h)] = build(context, variantFor(w, h))
                }
                return RemoteViews(map)
            }
            // Pre-12: portrait size is (min width, max height).
            val options = manager.getAppWidgetOptions(id)
            val w = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
            val h = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
            val variant = if (w <= 0 || h <= 0) {
                Variant(buttons = 4, labels = true, header = false)
            } else {
                variantFor(w.toFloat(), h.toFloat())
            }
            return build(context, variant)
        }

        private fun build(context: Context, variant: Variant): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_quick_actions)
            val torchOn = TorchController.isOn(context)
            val hasFlash = TorchController.hasFlash(context)

            views.setViewVisibility(R.id.qa_header, if (variant.header) View.VISIBLE else View.GONE)

            // Narrow: keep the two most-used jobs, Scan document + Flashlight.
            val narrow = variant.buttons < 4
            views.setViewVisibility(R.id.qa_btn_qr, if (narrow) View.GONE else View.VISIBLE)
            views.setViewVisibility(R.id.qa_btn_translate, if (narrow) View.GONE else View.VISIBLE)

            val labelVisibility = if (variant.labels) View.VISIBLE else View.GONE
            val labels = intArrayOf(
                R.id.qa_label_doc, R.id.qa_label_qr, R.id.qa_label_translate, R.id.qa_label_torch,
            )
            for (label in labels) {
                views.setViewVisibility(label, labelVisibility)
                views.setInt(label, "setMaxLines", if (variant.header) 2 else 1)
            }

            // Bigger buttons when the widget is two rows tall (Android 12+
            // can resize views in RemoteViews; older keeps the 40dp chips).
            if (Build.VERSION.SDK_INT >= 31) {
                val chip = if (variant.header) 52f else 40f
                val icons = intArrayOf(
                    R.id.qa_icon_doc, R.id.qa_icon_qr, R.id.qa_icon_translate, R.id.qa_icon_torch,
                )
                for (icon in icons) {
                    views.setViewLayoutWidth(icon, chip, TypedValue.COMPLEX_UNIT_DIP)
                    views.setViewLayoutHeight(icon, chip, TypedValue.COMPLEX_UNIT_DIP)
                }
            }

            views.setOnClickPendingIntent(R.id.qa_btn_doc, toolIntent(context, TOOL_DOC))
            views.setOnClickPendingIntent(R.id.qa_btn_qr, toolIntent(context, TOOL_QR))
            views.setOnClickPendingIntent(R.id.qa_btn_translate, toolIntent(context, TOOL_TRANSLATE))
            views.setOnClickPendingIntent(R.id.qa_header, launchIntent(context))

            // Flashlight: toggle in place, or open the tool (screen light)
            // on phones without a flash.
            views.setOnClickPendingIntent(
                R.id.qa_btn_torch,
                if (hasFlash) toggleIntent(context) else toolIntent(context, TOOL_FLASHLIGHT),
            )
            views.setImageViewResource(
                R.id.qa_icon_torch,
                if (torchOn) R.drawable.ic_qa_flashlight_lit else R.drawable.ic_qa_flashlight,
            )
            views.setInt(
                R.id.qa_icon_torch,
                "setBackgroundResource",
                if (torchOn) R.drawable.qa_chip_bg_on else R.drawable.qa_chip_bg,
            )
            val state = context.getString(if (torchOn) R.string.qa_state_on else R.string.qa_state_off)
            views.setContentDescription(
                R.id.qa_btn_torch,
                context.getString(R.string.qa_flashlight) + ", " + state,
            )
            return views
        }

        private fun toolIntent(context: Context, toolId: String): PendingIntent {
            val intent = Intent(
                Intent.ACTION_VIEW,
                Uri.parse("utilitytoolbox://tool/$toolId"),
                context,
                MainActivity::class.java,
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return PendingIntent.getActivity(
                context,
                toolId.hashCode(),
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        private fun launchIntent(context: Context): PendingIntent {
            val intent = Intent(context, MainActivity::class.java)
                .setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            return PendingIntent.getActivity(
                context,
                1,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        private fun toggleIntent(context: Context): PendingIntent {
            val intent = Intent(context, TorchToggleReceiver::class.java)
                .setAction(TorchToggleReceiver.ACTION_TOGGLE)
            return PendingIntent.getBroadcast(
                context,
                0,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
    }

    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        TorchController.startTracking(context)
        for (id in appWidgetIds) update(context, appWidgetManager, id)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        // Android 12+ picks from the size map itself; older versions need a
        // rebuild for the new size.
        if (Build.VERSION.SDK_INT < 31) update(context, appWidgetManager, appWidgetId)
    }
}
