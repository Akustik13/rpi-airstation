package com.akustik13.airstation_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Повітря»: фон за якістю повітря, кільце CO₂ з кольоровими зонами, плитки t° / вологість /
 *  PM2.5 / VOC зі стрілками тренду й підписом рівня (норма / посередньо / погано) кольором,
 *  графік за добу з зонами. Тап по кільцю чи плитці — графік саме цього показника (w_chart_<key>, вибір w_sel).
 *  Дані пише Dart (HomeWidgetSync). */
class AirWidget : HomeWidgetProvider() {
    companion object {
        const val SEL = "com.akustik13.airstation_app.AIR_SEL"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != SEL) {
            super.onReceive(context, intent)
            return
        }
        val d = HomeWidgetPlugin.getData(context)
        d.edit().putString("w_sel", intent.getStringExtra("key") ?: "").apply()
        val mgr = AppWidgetManager.getInstance(context)
        onUpdate(context, mgr, mgr.getAppWidgetIds(ComponentName(context, AirWidget::class.java)), d)
    }

    private fun select(context: Context, key: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            code,
            Intent(context, AirWidget::class.java).setAction(SEL).putExtra("key", key),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val level = widgetData.getString("w_level", "-1")?.toIntOrNull() ?: -1
        val bg = when (level) {
            0 -> R.drawable.wbg_good
            1 -> R.drawable.wbg_mid
            2, 3 -> R.drawable.wbg_bad
            else -> R.drawable.wbg_none
        }
        // ключ VOC/NOx — той, що пише Dart (w_voc_key)
        val tiles = listOf(
            Triple(R.id.w_tile_co2, "co2", 7701),
            Triple(R.id.w_tile_t, "temperature", 7702),
            Triple(R.id.w_tile_h, "humidity", 7703),
            Triple(R.id.w_tile_pm, "pm2_5", 7704),
            Triple(R.id.w_tile_voc, widgetData.getString("w_voc_key", "voc_index") ?: "voc_index", 7705),
        )
        var sel = widgetData.getString("w_sel", "") ?: ""
        if (sel.isEmpty() || widgetData.getString("w_chart_$sel", "").isNullOrEmpty()) sel = ""
        val chart = WidgetImg.load(widgetData.getString(if (sel.isEmpty()) "w_chart" else "w_chart_$sel", ""))
        val chartLbl = widgetData.getString(if (sel.isEmpty()) "w_chart_lbl" else "w_lbl_$sel", "") ?: ""
        val shownKey = if (sel.isEmpty()) widgetData.getString("w_chart_key", "") ?: "" else sel
        val ring = WidgetImg.load(widgetData.getString("w_ring", ""), 300)
        val showLvl = widgetData.getString("w_bars", "1") != "0"
        fun col(k: String): Int = try {
            Color.parseColor(widgetData.getString(k, "#94A3B8") ?: "#94A3B8")
        } catch (e: Exception) {
            Color.LTGRAY
        }
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.air_widget)
            v.setInt(R.id.w_root, "setBackgroundResource", bg)
            v.setTextViewText(R.id.w_face, widgetData.getString("w_face", "🌿"))
            v.setTextViewText(R.id.w_status, widgetData.getString("w_status", "AirStation"))
            v.setTextViewText(R.id.w_time, widgetData.getString("w_time", ""))
            v.setTextViewText(R.id.w_note, widgetData.getString("w_note", "Відкрийте додаток, щоб підключити станцію"))
            if (ring != null) v.setImageViewBitmap(R.id.w_ring, ring)
            for ((vid, key) in listOf(
                R.id.w_co2 to "w_co2", R.id.w_t to "w_t", R.id.w_h to "w_h", R.id.w_pm to "w_pm", R.id.w_voc to "w_voc",
            )) {
                v.setTextViewText(vid, widgetData.getString(key, "—"))
            }
            v.setTextViewText(R.id.w_voc_name, "🧪 " + (widgetData.getString("w_voc_name", "VOC") ?: "VOC"))
            for ((vid, key) in listOf(
                R.id.w_co2_lvl to "w_co2", R.id.w_t_lvl to "w_t", R.id.w_h_lvl to "w_h",
                R.id.w_pm_lvl to "w_pm", R.id.w_voc_lvl to "w_voc",
            )) {
                val t = widgetData.getString(key + "_lvl", "") ?: ""
                v.setTextViewText(vid, if (vid == R.id.w_co2_lvl && (t.isEmpty() || !showLvl)) "ppm" else t)
                v.setTextColor(vid, if (vid == R.id.w_co2_lvl && t.isEmpty()) Color.LTGRAY else col(key + "_col"))
                if (vid != R.id.w_co2_lvl) v.setViewVisibility(vid, if (showLvl && t.isNotEmpty()) View.VISIBLE else View.GONE)
            }
            if (chart != null) {
                v.setImageViewBitmap(R.id.w_chart, chart)
                v.setTextViewText(R.id.w_chart_lbl, chartLbl)
                v.setViewVisibility(R.id.w_chart_box, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.w_chart_box, View.GONE)
            }
            v.setOnClickPendingIntent(R.id.w_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            for ((tid, key, code) in tiles) {
                val on = key == shownKey && chart != null
                if (tid == R.id.w_tile_co2) {
                    v.setInt(tid, "setBackgroundResource", if (on) R.drawable.wchip_sel else 0)
                } else {
                    v.setInt(tid, "setBackgroundResource", if (on) R.drawable.wchip_sel else R.drawable.wchip)
                }
                v.setOnClickPendingIntent(tid, select(context, key, code))
            }
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
