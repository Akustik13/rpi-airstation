package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Погода»: надворі (датчик або інтернет), тиск з трендом, вологість, прогноз. Дані пише Dart (WeatherSync). */
class WeatherWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val trend = widgetData.getString("x_ptrend", "") ?: ""
        val trendColor = when {
            trend.startsWith("⇈") || trend.startsWith("↑") -> Color.parseColor("#34D399")
            trend.startsWith("⇊") -> Color.parseColor("#F87171")
            trend.startsWith("↓") -> Color.parseColor("#FBBF24")
            else -> Color.parseColor("#94A3B8")
        }
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.weather_widget)
            v.setTextViewText(R.id.x_place, widgetData.getString("x_place", "Погода"))
            v.setTextViewText(R.id.x_time, widgetData.getString("x_time", ""))
            v.setTextViewText(R.id.x_icon, widgetData.getString("x_icon", "·"))
            v.setTextViewText(R.id.x_out, widgetData.getString("x_out", "—"))
            v.setTextViewText(R.id.x_desc, widgetData.getString("x_desc", ""))
            v.setTextViewText(R.id.x_src, widgetData.getString("x_src", "надворі"))
            v.setTextViewText(R.id.x_p, widgetData.getString("x_p", "—"))
            v.setTextViewText(R.id.x_punit, widgetData.getString("x_punit", "гПа"))
            v.setTextViewText(R.id.x_ptrend, trend)
            v.setTextColor(R.id.x_ptrend, trendColor)
            v.setTextViewText(R.id.x_h, widgetData.getString("x_h", "—"))
            v.setTextViewText(R.id.x_fc, widgetData.getString("x_fc", "Відкрийте додаток, щоб підключити станцію"))
            v.setOnClickPendingIntent(R.id.x_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
