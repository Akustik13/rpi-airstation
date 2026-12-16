package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «AirStation»: підсумок якості повітря, CO₂, температура, вологість. Дані пише Dart (HomeWidgetSync). */
class AirWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val level = widgetData.getString("w_level", "-1")?.toIntOrNull() ?: -1
        val color = when (level) {
            0 -> Color.parseColor("#34D399")
            1 -> Color.parseColor("#FBBF24")
            2, 3 -> Color.parseColor("#F87171")
            else -> Color.parseColor("#94A3B8")
        }
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.air_widget)
            v.setTextViewText(R.id.w_status, widgetData.getString("w_status", "AirStation"))
            v.setTextColor(R.id.w_status, color)
            v.setTextColor(R.id.w_dot, color)
            v.setTextViewText(R.id.w_time, widgetData.getString("w_time", ""))
            v.setTextViewText(R.id.w_co2, widgetData.getString("w_co2", "—"))
            v.setTextViewText(R.id.w_t, widgetData.getString("w_t", "—"))
            v.setTextViewText(R.id.w_h, widgetData.getString("w_h", "—"))
            v.setTextViewText(R.id.w_note, widgetData.getString("w_note", "Відкрийте додаток, щоб підключити станцію"))
            v.setOnClickPendingIntent(R.id.w_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
