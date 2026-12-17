package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Пил і алергія»: ризик для алергіків і порада, пил у кімнаті (PM1…PM10 зі станції),
 *  якість повітря надворі й пилок (Open-Meteo / CAMS), графік PM2.5 за добу. Тап — сторінка «Алергія».
 *  Дані пише Dart (AllergySync). */
class AllergyWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val level = widgetData.getString("a_level", "-1")?.toIntOrNull() ?: -1
        val bg = when (level) {
            0, 1 -> R.drawable.wbg_good
            2 -> R.drawable.wbg_mid
            3, 4 -> R.drawable.wbg_bad
            else -> R.drawable.wbg_none
        }
        val chart = WidgetImg.load(widgetData.getString("a_chart", ""))
        fun col(k: String): Int = try {
            Color.parseColor(widgetData.getString(k, "#94A3B8") ?: "#94A3B8")
        } catch (e: Exception) {
            Color.LTGRAY
        }
        val pollen = arrayOf(
            intArrayOf(R.id.a_p0, R.id.a_p0_name, R.id.a_p0_val, R.id.a_p0_lvl),
            intArrayOf(R.id.a_p1, R.id.a_p1_name, R.id.a_p1_val, R.id.a_p1_lvl),
            intArrayOf(R.id.a_p2, R.id.a_p2_name, R.id.a_p2_val, R.id.a_p2_lvl),
        )
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.allergy_widget)
            v.setInt(R.id.a_root, "setBackgroundResource", bg)
            v.setTextViewText(R.id.a_face, widgetData.getString("a_face", "🤧"))
            v.setTextViewText(R.id.a_risk, widgetData.getString("a_risk", "Пил і алергія"))
            v.setTextViewText(R.id.a_time, widgetData.getString("a_time", ""))
            v.setTextViewText(R.id.a_advice, widgetData.getString("a_advice", "Відкрийте додаток, щоб підключити станцію"))
            for ((vid, key) in listOf(
                R.id.a_pm1 to "a_pm1", R.id.a_pm25 to "a_pm25", R.id.a_pm4 to "a_pm4", R.id.a_pm10 to "a_pm10",
            )) {
                v.setTextViewText(vid, widgetData.getString(key, "—"))
                v.setTextColor(vid, col(key + "_col"))
            }
            v.setTextViewText(R.id.a_out, widgetData.getString("a_out", "Надворі: немає даних"))
            v.setTextColor(R.id.a_out, col("a_out_col"))
            val none = widgetData.getString("a_pollen_none", "") ?: ""
            v.setTextViewText(R.id.a_pollen_none, none)
            v.setViewVisibility(R.id.a_pollen_none, if (none.isEmpty()) View.GONE else View.VISIBLE)
            for ((i, ids) in pollen.withIndex()) {
                val name = widgetData.getString("a_p${i}_name", "") ?: ""
                v.setViewVisibility(ids[0], if (name.isEmpty()) View.GONE else View.VISIBLE)
                v.setTextViewText(ids[1], name)
                v.setTextViewText(ids[2], widgetData.getString("a_p${i}_val", ""))
                v.setTextViewText(ids[3], widgetData.getString("a_p${i}_lvl", ""))
                v.setTextColor(ids[3], col("a_p${i}_col"))
            }
            if (chart != null) v.setImageViewBitmap(R.id.a_chart, chart)
            v.setViewVisibility(R.id.a_chart, if (chart != null) View.VISIBLE else View.GONE)
            v.setOnClickPendingIntent(
                R.id.a_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://allergy")),
            )
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
