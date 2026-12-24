package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Кімнати»: станція й мітки разом, кімната за кімнатою. У заголовку найгірша кімната («Ванна: дуже
 *  волого») або «Удома все добре», значок брелока і час даних. Високий віджет — плитки по дві в ряд, низький —
 *  одна смужка маленьких; що не вмістилось, видно як «+2». Тап по плитці — кімната, по заголовку — усі мітки.
 *  Людина не вдома з брелоком — першою «Зі мною» (на весь ряд, коли рядів хоч два), під нею кімнати.
 *  Клас зветься TagsWidget, бо замінив віджет «Мітки»: так уже поставлені на екран віджети оновлюються самі. */
class TagsWidget : HomeWidgetProvider() {
    companion object {
        val ROWS = intArrayOf(R.id.r_row0, R.id.r_row1, R.id.r_row2, R.id.r_row3)

        /** Від цієї висоти, dp, — великі плитки; від [HEAD_H] — із заголовком. */
        const val TILES_H = 190
        const val HEAD_H = 105
        const val TILE_DP = 74
        const val MINI_DP = 78
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        onUpdate(context, appWidgetManager, intArrayOf(appWidgetId), HomeWidgetPlugin.getData(context))
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val d = RoomsData(widgetData)
        for (id in appWidgetIds) {
            val o = appWidgetManager.getAppWidgetOptions(id)
            // портрет: ширина — MIN_WIDTH, висота — MAX_HEIGHT
            val w = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0).let { if (it > 0) it else 320 }
            val h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0).let { if (it > 0) it else 220 }
            appWidgetManager.updateAppWidget(id, build(context, d, w, h))
        }
    }

    fun build(context: Context, d: RoomsData, w: Int, h: Int): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.tags_widget)
        val me = d.me?.takeIf { it.away }
        val n = d.rooms.size
        val items = n + (if (me != null) 1 else 0)
        val head = h >= HEAD_H || items == 0
        // одна-дві кімнати — великі плитки й у віджеті середньої висоти
        val tiles = h >= TILES_H || (head && items in 1..2)
        val perRow = if (tiles) (if (w < 200) 1 else 2) else (w / MINI_DP).coerceIn(1, 4)
        val rows = if (tiles) ((h - 42) / TILE_DP).coerceIn(1, ROWS.size) else 1
        // «Зі мною» — окремим рядом на всю ширину, коли рядів хоч два; інакше — першою плиткою в ряду
        val meWide = me != null && tiles && rows >= 2
        val slots = if (meWide) perRow * (rows - 1) else perRow * rows - (if (me != null) 1 else 0)
        val shown = minOf(n, slots.coerceAtLeast(0))

        v.setViewVisibility(R.id.r_head, if (head) View.VISIBLE else View.GONE)
        v.setTextViewText(R.id.r_title, d.title)
        v.setTextColor(R.id.r_dot, if (d.stale) RoomsData.DIM else d.titleColor)
        v.setTextViewText(R.id.r_more, "+${n - shown}")
        v.setViewVisibility(R.id.r_more, if (n > shown) View.VISIBLE else View.GONE)
        v.setTextViewText(R.id.r_time, d.time)
        // вузький віджет: місце — заголовку, час лише коли дані давні
        v.setViewVisibility(R.id.r_time, if (w < 230 && !d.stale) View.GONE else View.VISIBLE)
        v.setTextColor(R.id.r_time, if (d.stale) RoomsData.YELLOW else RoomsData.MUTED)
        // брелок уже на плитці «Зі мною» — значок у заголовку зайвий
        v.setViewVisibility(R.id.r_key, if (d.key.isEmpty() || me != null) View.GONE else View.VISIBLE)
        v.setInt(R.id.r_key, "setColorFilter", if (d.key == "near" && !d.stale) RoomsData.GREEN else RoomsData.DIM)
        v.setViewVisibility(R.id.r_empty, if (items == 0) View.VISIBLE else View.GONE)
        v.setOnClickPendingIntent(R.id.r_head, RoomsData.open(context, "airstation://tags"))
        v.setOnClickPendingIntent(R.id.r_empty, RoomsData.open(context, "airstation://tags"))

        val cells = (if (me != null && !meWide) listOf(me) else emptyList()) + d.rooms.subList(0, shown)
        var next = 0
        for ((i, row) in ROWS.withIndex()) {
            v.removeAllViews(row)
            if (meWide && i == 0) {
                val t = RemoteViews(context.packageName, R.layout.rooms_me)
                d.bindWide(context, t, me!!)
                v.addView(row, t)
                v.setViewVisibility(row, View.VISIBLE)
                continue
            }
            val part = cells.subList(next, minOf(next + perRow, cells.size))
            next += part.size
            v.setViewVisibility(row, if (part.isEmpty()) View.GONE else View.VISIBLE)
            for (r in part) {
                val t = RemoteViews(context.packageName, if (tiles) R.layout.rooms_tile else R.layout.rooms_mini)
                d.bind(context, t, r, hasSub = tiles)
                v.addView(row, t)
            }
        }
        return v
    }
}
