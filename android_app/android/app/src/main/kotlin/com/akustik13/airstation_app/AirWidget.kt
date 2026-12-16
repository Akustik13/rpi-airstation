package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «AirStation»: фон-градієнт за якістю повітря, смайл, CO₂ / t° / вологість з міні-шкалами.
 *  Дані пише Dart (HomeWidgetSync). */
class AirWidget : HomeWidgetProvider() {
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
        fun pct(k: String) = widgetData.getString(k, "0")?.toIntOrNull()?.coerceIn(0, 100) ?: 0
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.air_widget)
            v.setInt(R.id.w_root, "setBackgroundResource", bg)
            v.setTextViewText(R.id.w_face, widgetData.getString("w_face", "🌿"))
            v.setTextViewText(R.id.w_status, widgetData.getString("w_status", "AirStation"))
            v.setTextViewText(R.id.w_time, widgetData.getString("w_time", ""))
            v.setTextViewText(R.id.w_co2, widgetData.getString("w_co2", "—"))
            v.setTextViewText(R.id.w_t, widgetData.getString("w_t", "—"))
            v.setTextViewText(R.id.w_h, widgetData.getString("w_h", "—"))
            v.setProgressBar(R.id.w_co2_bar, 100, pct("w_co2_pct"), false)
            v.setProgressBar(R.id.w_t_bar, 100, pct("w_t_pct"), false)
            v.setProgressBar(R.id.w_h_bar, 100, pct("w_h_pct"), false)
            v.setTextViewText(R.id.w_note, widgetData.getString("w_note", "Відкрийте додаток, щоб підключити станцію"))
            v.setOnClickPendingIntent(R.id.w_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
