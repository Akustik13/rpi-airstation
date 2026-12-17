package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Астро»: магнітні бурі (Kp зараз, графік за добу + прогноз), Місяць, ретроградні планети, порада.
 *  Тап — детальна сторінка «Астро» в додатку (airstation://astro).
 *  Дані пише Dart (WeatherSync.push / composeStorm). */
class StormWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val bg = when (widgetData.getString("k_bg", "calm")) {
            "active" -> R.drawable.wbg_active
            "storm" -> R.drawable.wbg_storm
            "severe" -> R.drawable.wbg_severe
            else -> R.drawable.wbg_calm
        }
        val chart = WidgetImg.load(widgetData.getString("k_chart", ""))
        val moon = WidgetImg.load(widgetData.getString("k_moon_img", ""), 160)
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.storm_widget)
            v.setInt(R.id.k_root, "setBackgroundResource", bg)
            v.setTextViewText(R.id.k_time, widgetData.getString("k_time", ""))
            v.setTextViewText(R.id.k_emoji, widgetData.getString("k_emoji", "🧲"))
            v.setTextViewText(R.id.k_kp, widgetData.getString("k_kp", "—"))
            v.setTextViewText(R.id.k_status, widgetData.getString("k_status", "Відкрийте додаток"))
            v.setTextViewText(R.id.k_moon, widgetData.getString("k_moon", ""))
            if (moon != null) v.setImageViewBitmap(R.id.k_moon_img, moon)
            v.setViewVisibility(R.id.k_moon_img, if (moon != null) View.VISIBLE else View.GONE)
            for ((vid, key) in listOf(R.id.k_retro to "k_retro", R.id.k_tip to "k_tip", R.id.k_loc to "k_loc")) {
                val t = widgetData.getString(key, "") ?: ""
                v.setTextViewText(vid, t)
                v.setViewVisibility(vid, if (t.isEmpty()) View.GONE else View.VISIBLE)
            }
            v.setTextViewText(R.id.k_note, widgetData.getString("k_note", ""))
            if (chart != null) {
                v.setImageViewBitmap(R.id.k_chart, chart)
                v.setViewVisibility(R.id.k_chart, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.k_chart, View.GONE)
            }
            v.setOnClickPendingIntent(R.id.k_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://astro")))
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
