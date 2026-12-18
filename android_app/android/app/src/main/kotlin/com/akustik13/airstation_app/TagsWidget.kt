package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.text.SpannableString
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/** Віджет «Мітки»: до 6 BLE-міток — значення, де стоїть, хто її чує і з яким сигналом. Дані пише Dart
 *  (TagsWidgetSync): t_n, t_total, t_upd і для кожного рядка N: t_name_N, t_room_N, t_val_N, t_val2_N,
 *  t_vcol_N (#rrggbb або ""), t_ts_N (мс останніх даних, 0 — ще не чули), t_gap_N / t_lost_N (с: 3 і 10
 *  пропущених пакетів), t_link_N (висновок станції: ok | gaps | lost | none), t_carry_N, t_stl_N (станція не
 *  чує, телефон чує), t_who_N (хто чув під час запису: both | station | phone | ""), t_sig_N (його сигнал, дБм),
 *  t_batp_N (батарея, %), t_bat_N (батарея сідає), t_mac_N. Стан зв'язку тут перераховується за часом — гірший
 *  з висновку станції й віку даних: зелена крапка — на зв'язку, жовта — пропуски, помаранчева й сірі значення —
 *  немає зв'язку з HH:MM, брелок, якого немає поруч, — спокійно сіре «не поруч». Тап по рядку — сторінка мітки,
 *  по заголовку — усі мітки. */
class TagsWidget : HomeWidgetProvider() {
    companion object {
        const val ROWS = 6
        val ROW = intArrayOf(R.id.t_row0, R.id.t_row1, R.id.t_row2, R.id.t_row3, R.id.t_row4, R.id.t_row5)
        val DOT = intArrayOf(R.id.t_dot0, R.id.t_dot1, R.id.t_dot2, R.id.t_dot3, R.id.t_dot4, R.id.t_dot5)
        val NAME = intArrayOf(R.id.t_name0, R.id.t_name1, R.id.t_name2, R.id.t_name3, R.id.t_name4, R.id.t_name5)
        val SUB = intArrayOf(R.id.t_sub0, R.id.t_sub1, R.id.t_sub2, R.id.t_sub3, R.id.t_sub4, R.id.t_sub5)
        val VAL = intArrayOf(R.id.t_val0, R.id.t_val1, R.id.t_val2, R.id.t_val3, R.id.t_val4, R.id.t_val5)
        val VAL2 = intArrayOf(R.id.t_val20, R.id.t_val21, R.id.t_val22, R.id.t_val23, R.id.t_val24, R.id.t_val25)
        const val GREEN = 0xFF34D399.toInt()
        const val YELLOW = 0xFFFBBF24.toInt()
        const val ORANGE = 0xFFFB923C.toInt()
        const val GREY = 0xFF94A3B8.toInt()
        const val WHITE = 0xFFFFFFFF.toInt()
        const val DIM = 0xB3FFFFFF.toInt()
        const val FAINT = 0x55FFFFFF
        val RANK = mapOf("ok" to 0, "gaps" to 1, "lost" to 2, "none" to 3)
        const val STALE_MS = 10 * 60 * 1000L

        /** Висота рядка з відступом, dp (рядок 44 + 3), і заголовка. */
        const val ROW_DP = 47
        const val HEAD_DP = 36
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        // змінили розмір — більше чи менше рядків
        onUpdate(context, appWidgetManager, intArrayOf(appWidgetId), HomeWidgetPlugin.getData(context))
    }

    private fun str(d: SharedPreferences, k: String, def: String = ""): String = d.getString(k, def) ?: def

    private fun num(d: SharedPreferences, k: String): Long = str(d, k, "0").toLongOrNull() ?: 0L

    /** «14:32» сьогодні, інакше «17.12». */
    private fun hm(ms: Long): String {
        val now = Calendar.getInstance()
        val c = Calendar.getInstance().apply { timeInMillis = ms }
        val today = now.get(Calendar.YEAR) == c.get(Calendar.YEAR) &&
            now.get(Calendar.DAY_OF_YEAR) == c.get(Calendar.DAY_OF_YEAR)
        return SimpleDateFormat(if (today) "HH:mm" else "dd.MM", Locale.getDefault()).format(Date(ms))
    }

    /** Сигнал стовпчиками ▂▄▆█, як на телефоні: яскраві — скільки є, решта тьмяні. */
    private fun bars(rssi: Int, color: Int): CharSequence {
        val lv = when {
            rssi >= -60 -> 4
            rssi >= -70 -> 3
            rssi >= -80 -> 2
            rssi >= -90 -> 1
            else -> 0
        }
        val s = SpannableString("▂▄▆█")
        if (lv > 0) s.setSpan(ForegroundColorSpan(color), 0, lv, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        if (lv < 4) s.setSpan(ForegroundColorSpan(FAINT), lv, 4, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        return s
    }

    private fun open(context: Context, uri: String) =
        HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse(uri))

    /** Стан зв'язку рядка зараз: гірший з висновку станції й віку даних. */
    private fun stateOf(d: SharedPreferences, i: Int, now: Long): String {
        val ts = num(d, "t_ts_$i")
        if (ts <= 0) return "none"
        val gap = num(d, "t_gap_$i").let { if (it > 0) it else 90L }
        val lost = num(d, "t_lost_$i").let { if (it > 0) it else 300L }
        val age = (now - ts) / 1000
        val byAge = when {
            age > lost -> "lost"
            age > gap -> "gaps"
            else -> "ok"
        }
        val given = str(d, "t_link_$i", "ok")
        return if ((RANK[given] ?: 0) > (RANK[byAge] ?: 0)) given else byAge
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val now = System.currentTimeMillis()
        val n = (str(widgetData, "t_n", "0").toIntOrNull() ?: 0).coerceIn(0, ROWS)
        val total = str(widgetData, "t_total", "0").toIntOrNull() ?: n
        val upd = num(widgetData, "t_upd")
        val states = Array(n) { stateOf(widgetData, it, now) }
        val active = states.count { it == "ok" || it == "gaps" }
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.tags_widget)
            // скільки рядків уміщається по висоті
            val opts = appWidgetManager.getAppWidgetOptions(id)
            val h = maxOf(
                opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0),
                opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0),
            )
            val fit = if (h <= 0) 3 else ((h - HEAD_DP) / ROW_DP).coerceIn(1, ROWS)
            val shown = minOf(n, fit)
            val more = total - shown
            // «Мітки · 3 з 5 на зв'язку  +2»
            val title = StringBuilder("Мітки")
            if (n > 0) title.append(" · $active з $n на зв'язку")
            if (more > 0) title.append("  +$more")
            v.setTextViewText(R.id.t_title, title.toString())
            // дані давні (додаток давно не оновлював) — показати, від коли вони
            val stale = upd > 0 && now - upd > STALE_MS
            v.setTextViewText(R.id.t_upd, if (upd <= 0) "" else if (stale) "дані о ${hm(upd)}" else hm(upd))
            v.setTextColor(R.id.t_upd, if (stale) YELLOW else DIM)
            v.setViewVisibility(R.id.t_empty, if (n == 0) View.VISIBLE else View.GONE)
            v.setOnClickPendingIntent(R.id.t_head, open(context, "airstation://tags"))
            v.setOnClickPendingIntent(R.id.t_empty, open(context, "airstation://tags"))
            for (i in 0 until ROWS) {
                if (i >= shown) {
                    v.setViewVisibility(ROW[i], View.GONE)
                    continue
                }
                v.setViewVisibility(ROW[i], View.VISIBLE)
                val state = states[i]
                val ts = num(widgetData, "t_ts_$i")
                val carry = str(widgetData, "t_carry_$i") == "1"
                val room = str(widgetData, "t_room_$i")
                val stationLost = str(widgetData, "t_stl_$i") == "1"
                val sig = str(widgetData, "t_sig_$i").toIntOrNull()
                val bat = str(widgetData, "t_batp_$i").toIntOrNull()
                val who = when (str(widgetData, "t_who_$i")) {
                    "both" -> "станція, телефон"
                    "station" -> "станція"
                    "phone" -> "телефон"
                    else -> ""
                }
                val sub = SpannableStringBuilder()
                fun add(t: CharSequence) {
                    if (t.isEmpty()) return
                    if (sub.isNotEmpty()) sub.append(" · ")
                    sub.append(t)
                }
                val dot: Int
                val subColor: Int
                when {
                    state == "none" -> {
                        dot = GREY; subColor = GREY
                        add(room); add("ще немає даних")
                    }
                    state == "lost" && carry -> {
                        dot = GREY; subColor = GREY
                        add("не поруч з ${hm(ts)}")
                    }
                    state == "lost" -> {
                        dot = ORANGE; subColor = ORANGE
                        add("ніхто не чує з ${hm(ts)}")
                    }
                    else -> {
                        val warn = state == "gaps" || stationLost
                        dot = if (warn) YELLOW else GREEN
                        subColor = if (warn) YELLOW else GREY
                        add(room)
                        if (state == "gaps") add("пропуски")
                        // хто чує і з яким сигналом: «станція ▂▄▆█»
                        if (who.isNotEmpty()) {
                            val w = SpannableStringBuilder(who)
                            if (sig != null) w.append(' ').append(bars(sig, if (warn) YELLOW else GREEN))
                            add(w)
                        }
                        if (stationLost) add("станція не чує")
                        if (sub.isEmpty()) add("на зв'язку")
                    }
                }
                if (bat != null) {
                    val b = SpannableString("бат. $bat%")
                    if (bat <= 20) b.setSpan(ForegroundColorSpan(ORANGE), 0, b.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    add(b)
                }
                val old = state == "lost" || state == "none"
                val name = str(widgetData, "t_name_$i")
                v.setTextViewText(NAME[i], if (str(widgetData, "t_bat_$i") == "1") "$name ⚠" else name)
                v.setTextViewText(SUB[i], sub)
                v.setTextColor(SUB[i], subColor)
                v.setTextColor(DOT[i], dot)
                v.setTextViewText(VAL[i], str(widgetData, "t_val_$i", "—"))
                // застарілі значення — сірим, як на екрані станції; інакше колір зони комфорту
                val vcol = str(widgetData, "t_vcol_$i")
                v.setTextColor(
                    VAL[i],
                    if (old) GREY else if (vcol.isEmpty()) WHITE else try { Color.parseColor(vcol) } catch (e: Exception) { WHITE },
                )
                val v2 = str(widgetData, "t_val2_$i")
                v.setTextViewText(VAL2[i], v2)
                v.setViewVisibility(VAL2[i], if (v2.isEmpty()) View.GONE else View.VISIBLE)
                v.setOnClickPendingIntent(ROW[i], open(context, "airstation://tag?i=$i"))
            }
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
