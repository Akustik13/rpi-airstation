package com.akustik13.airstation_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Спогад дня»: фото ранкового альбому зі стрілками ‹ › і самостійним гортанням (налаштування
 *  «Віджети» → як часто). Тап по фото — альбом у додатку з цього ж фото.
 *  Дані пише Dart (PhotoToday.pushWidget): m_imgs / m_titles / m_subs (через \n), m_idx + m_t0 (старт),
 *  m_rot (хв, 0 — лише стрілками). Поточне фото = (m_idx + минуло інтервалів від m_t0) mod n. */
class MemoryWidget : HomeWidgetProvider() {
    companion object {
        const val PREV = "com.akustik13.airstation_app.MEMORY_PREV"
        const val NEXT = "com.akustik13.airstation_app.MEMORY_NEXT"

        fun list(d: SharedPreferences, k: String): List<String> =
            (d.getString(k, "") ?: "").split('\n').filter { it.isNotEmpty() }

        fun current(d: SharedPreferences, n: Int, now: Long = System.currentTimeMillis()): Int {
            if (n <= 0) return 0
            val idx = d.getString("m_idx", "0")?.toIntOrNull() ?: 0
            val t0 = d.getString("m_t0", "0")?.toLongOrNull() ?: 0L
            val rot = d.getString("m_rot", "60")?.toLongOrNull() ?: 60L
            val steps = if (rot > 0 && now > t0) ((now - t0) / (rot * 60000L)).toInt() else 0
            return ((idx + steps) % n + n) % n
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val step = when (intent.action) {
            PREV -> -1
            NEXT -> 1
            else -> 0
        }
        if (step == 0) {
            super.onReceive(context, intent)
            return
        }
        val d = HomeWidgetPlugin.getData(context)
        val n = maxOf(list(d, "m_imgs").size, 1)
        val cur = current(d, n)
        // ручне гортання: нова точка відліку, далі автогортання продовжується з цього фото
        d.edit()
            .putString("m_idx", "${((cur + step) % n + n) % n}")
            .putString("m_t0", "${System.currentTimeMillis()}")
            .apply()
        val mgr = AppWidgetManager.getInstance(context)
        val ids = mgr.getAppWidgetIds(ComponentName(context, MemoryWidget::class.java))
        onUpdate(context, mgr, ids, d)
    }

    private fun arrow(context: Context, action: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            code,
            Intent(context, MemoryWidget::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val imgs = list(widgetData, "m_imgs")
        val titles = list(widgetData, "m_titles")
        val subs = list(widgetData, "m_subs")
        val i = current(widgetData, imgs.size)
        val bmp = WidgetImg.load(imgs.getOrNull(i) ?: widgetData.getString("m_img", ""))
        val title = titles.getOrNull(i) ?: widgetData.getString("m_title", "Спогад дня")
        val sub = subs.getOrNull(i) ?: widgetData.getString("m_sub", "Відкрийте додаток — підготую добірку")
        val arrows = if (imgs.size > 1) View.VISIBLE else View.GONE
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.memory_widget)
            if (bmp != null) {
                v.setImageViewBitmap(R.id.m_img, bmp)
                v.setViewVisibility(R.id.m_img, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.m_img, View.GONE)
            }
            v.setTextViewText(R.id.m_title, title)
            v.setTextViewText(R.id.m_sub, sub)
            v.setViewVisibility(R.id.m_prev, arrows)
            v.setViewVisibility(R.id.m_next, arrows)
            v.setOnClickPendingIntent(R.id.m_prev, arrow(context, PREV, 7401))
            v.setOnClickPendingIntent(R.id.m_next, arrow(context, NEXT, 7402))
            v.setOnClickPendingIntent(
                R.id.m_root,
                HomeWidgetLaunchIntent.getActivity(
                    context,
                    MainActivity::class.java,
                    Uri.parse("airstation://morning?i=$i"),
                ),
            )
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
