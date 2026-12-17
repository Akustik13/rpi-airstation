package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Погода»: ліворуч зараз (датчик або інтернет, тиск з трендом, вологість), праворуч 4 дні прогнозу
 *  (x_d0…x_d3: день, іконка, макс/мін, опади). Розтягнули по висоті (≥ 250 dp) — графіки t° і тиску.
 *  Дані пише Dart (WeatherSync). */
class WeatherWidget : HomeWidgetProvider() {
    private val days = arrayOf(
        intArrayOf(R.id.x_d0_name, R.id.x_d0_icon, R.id.x_d0_max, R.id.x_d0_min, R.id.x_d0_pr),
        intArrayOf(R.id.x_d1_name, R.id.x_d1_icon, R.id.x_d1_max, R.id.x_d1_min, R.id.x_d1_pr),
        intArrayOf(R.id.x_d2_name, R.id.x_d2_icon, R.id.x_d2_max, R.id.x_d2_min, R.id.x_d2_pr),
        intArrayOf(R.id.x_d3_name, R.id.x_d3_icon, R.id.x_d3_max, R.id.x_d3_min, R.id.x_d3_pr),
    )
    private val fields = arrayOf("name", "icon", "max", "min", "pr")

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        // змінили розмір — показати/сховати графіки
        onUpdate(context, appWidgetManager, intArrayOf(appWidgetId), HomeWidgetPlugin.getData(context))
    }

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
        val pchart = WidgetImg.load(widgetData.getString("x_pchart", ""))
        val haveDays = !widgetData.getString("x_d0_name", "").isNullOrEmpty()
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
            val astro = widgetData.getString("x_astro", "") ?: ""
            v.setTextViewText(R.id.x_astro, astro)
            v.setViewVisibility(R.id.x_astro, if (astro.isEmpty()) View.GONE else View.VISIBLE)
            for ((i, ids) in days.withIndex()) {
                for ((j, vid) in ids.withIndex()) {
                    v.setTextViewText(vid, widgetData.getString("x_d${i}_${fields[j]}", ""))
                }
            }
            v.setViewVisibility(R.id.x_days, if (haveDays) View.VISIBLE else View.GONE)
            v.setTextViewText(R.id.x_fc, widgetData.getString("x_fc", "Відкрийте додаток, щоб підключити станцію"))
            v.setViewVisibility(R.id.x_fc, if (haveDays) View.GONE else View.VISIBLE)
            // графіки — лише коли віджет високий
            val opts = appWidgetManager.getAppWidgetOptions(id)
            val h = maxOf(
                opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0),
                opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0),
            )
            val tall = h >= 250 && (chart != null || pchart != null)
            v.setViewVisibility(R.id.x_charts, if (tall) View.VISIBLE else View.GONE)
            if (chart != null) v.setImageViewBitmap(R.id.x_chart, chart)
            v.setViewVisibility(R.id.x_chart, if (chart != null) View.VISIBLE else View.GONE)
            if (pchart != null) v.setImageViewBitmap(R.id.x_pchart, pchart)
            v.setViewVisibility(R.id.x_pchart, if (pchart != null) View.VISIBLE else View.GONE)
            v.setViewVisibility(R.id.x_plbl, if (pchart != null) View.VISIBLE else View.GONE)
            v.setTextViewText(R.id.x_plbl, widgetData.getString("x_plbl", "🧭 Тиск"))
            v.setTextViewText(R.id.x_tlbl, widgetData.getString("x_tlbl", "🌡 Температура · 2 доби"))
            v.setOnClickPendingIntent(R.id.x_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
