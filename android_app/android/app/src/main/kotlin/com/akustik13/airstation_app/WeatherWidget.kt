package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.view.View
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
        val bg = when (widgetData.getString("x_bg", "day")) {
            "night" -> R.drawable.wbg_night
            "cloud" -> R.drawable.wbg_cloud
            "rain" -> R.drawable.wbg_rain
            "snow" -> R.drawable.wbg_snow
            else -> R.drawable.wbg_day
        }
        val chart = WidgetImg.load(widgetData.getString("x_chart", ""))
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.weather_widget)
            v.setInt(R.id.x_root, "setBackgroundResource", bg)
            v.setTextViewText(R.id.x_place, widgetData.getString("x_place", "Погода"))
            v.setTextViewText(R.id.x_time, widgetData.getString("x_time", ""))
            v.setTextViewText(R.id.x_icon, widgetData.getString("x_icon", "·"))
            v.setTextViewText(R.id.x_out, widgetData.getString("x_out", "—"))
            v.setTextViewText(R.id.x_desc, widgetData.getString("x_desc", ""))
            v.setTextViewText(R.id.x_src, widgetData.getString("x_src", "надворі"))
            v.setTextViewText(R.id.x_p, widgetData.getString("x_p", "—"))
            v.setTextViewText(R.id.x_punit, widgetData.getString("x_punit", "гПа"))
            v.setTextViewText(R.id.x_ptrend, trend)
            v.setTextViewText(R.id.x_h, widgetData.getString("x_h", "—"))
            v.setTextViewText(R.id.x_astro, widgetData.getString("x_astro", ""))
            v.setTextViewText(R.id.x_fc, widgetData.getString("x_fc", "Відкрийте додаток, щоб підключити станцію"))
            if (chart != null) {
                v.setImageViewBitmap(R.id.x_chart, chart)
                v.setViewVisibility(R.id.x_chart, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.x_chart, View.GONE)
            }
            v.setOnClickPendingIntent(R.id.x_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
