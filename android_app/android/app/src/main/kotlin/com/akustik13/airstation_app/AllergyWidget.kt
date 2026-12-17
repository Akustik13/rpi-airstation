package com.akustik13.airstation_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Пил і алергія»: ризик для алергіків і порада, пил у кімнаті (PM1…PM10 зі станції),
 *  якість повітря надворі й пилок (Open-Meteo / CAMS), графік PM2.5 за добу. Тап — сторінка «Алергія».
 *  Дані пише Dart (AllergySync). Тап по плитці PM — графік саме цієї фракції (картинки готові заздалегідь,
 *  a_chart_<key>, вибір a_sel зберігається тут же). */
class AllergyWidget : HomeWidgetProvider() {
    companion object {
        const val SEL = "com.akustik13.airstation_app.ALLERGY_SEL"
        val TILES = listOf(
            Triple(R.id.a_t1, "pm1_0", 7501),
            Triple(R.id.a_t25, "pm2_5", 7502),
            Triple(R.id.a_t4, "pm4_0", 7503),
            Triple(R.id.a_t10, "pm10", 7504),
        )
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != SEL) {
            super.onReceive(context, intent)
            return
        }
        val d = HomeWidgetPlugin.getData(context)
        d.edit().putString("a_sel", intent.getStringExtra("key") ?: "pm2_5").apply()
        val mgr = AppWidgetManager.getInstance(context)
        onUpdate(context, mgr, mgr.getAppWidgetIds(ComponentName(context, AllergyWidget::class.java)), d)
    }

    private fun select(context: Context, key: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            code,
            Intent(context, AllergyWidget::class.java).setAction(SEL).putExtra("key", key),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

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
        val sel = widgetData.getString("a_sel", "pm2_5") ?: "pm2_5"
        val chart = WidgetImg.load(widgetData.getString("a_chart_$sel", ""))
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
            for ((tid, key, code) in TILES) {
                v.setInt(tid, "setBackgroundResource", if (key == sel) R.drawable.wchip_sel else R.drawable.wchip)
                v.setOnClickPendingIntent(tid, select(context, key, code))
            }
            val lbl = widgetData.getString("a_lbl_$sel", "") ?: ""
            v.setTextViewText(R.id.a_chart_lbl, lbl)
            v.setViewVisibility(R.id.a_chart_lbl, if (lbl.isNotEmpty()) View.VISIBLE else View.GONE)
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
