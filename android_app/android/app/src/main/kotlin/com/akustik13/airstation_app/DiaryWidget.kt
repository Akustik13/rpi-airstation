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
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.TimeZone

/** Віджет «Як ви?» — щоденник самопочуття одним дотиком (сервер v6.93, /api/<id>/diary).
 *  Згорнутий вигляд — смужки сьогоднішніх оцінок (d_today: {"well":4,"headache":5,"t":ms}); тап по них
 *  розгортає рядки смайлів (EXPAND), після оцінки всіх шкал або через 3 хв — знову смужки.
 *  Рядки — шкали, які людина обрала в налаштуваннях щоденника (Dart пише d_rows = "well,headache,sleep"
 *  і підписи d_l0..d_l3): well/mood — поля запису, решта — scores {key: 1..5}.
 *  Тап по смайлу — запис іде одразу на сервер (d_url, d_auth, d_person). Наступні тапи протягом 15 хв
 *  по інших шкалах доповнюють той самий запис (PUT). Без мережі — рядок JSON у d_queue,
 *  додаток дошле пізніше (Diary.flush). Тап по заголовку/підказці — сторінка «Самопочуття». */
class DiaryWidget : HomeWidgetProvider() {
    companion object {
        const val SET = "com.akustik13.airstation_app.DIARY_SET"
        const val EXPAND = "com.akustik13.airstation_app.DIARY_EXPAND"
        const val COLLAPSE = "com.akustik13.airstation_app.DIARY_COLLAPSE"
        const val EXPAND_MS = 3 * 60 * 1000L
        const val TODAY_MS = 18 * 3600 * 1000L
        val PAIN = arrayOf("", "Дуже сильно", "Сильно", "Помірно", "Ледь", "Немає")
        val QUALITY = arrayOf("", "Жахливо", "Погано", "Так собі", "Добре", "Чудово")
        val WORDS = arrayOf("", "Дуже погано", "Погано", "Нормально", "Добре", "Чудово")
        val BAR = intArrayOf(R.id.d_s0, R.id.d_s1, R.id.d_s2, R.id.d_s3)
        val BAR_L = intArrayOf(R.id.d_sl0, R.id.d_sl1, R.id.d_sl2, R.id.d_sl3)
        val BAR_P = intArrayOf(R.id.d_sp0, R.id.d_sp1, R.id.d_sp2, R.id.d_sp3)
        val BAR_V = intArrayOf(R.id.d_sv0, R.id.d_sv1, R.id.d_sv2, R.id.d_sv3)

        fun word(key: String, v: Int): String = when {
            v !in 1..5 -> "—"
            key == "well" || key == "mood" -> WORDS[v]
            key == "sleep" -> QUALITY[v]
            else -> PAIN[v]
        }

        /** Останні оцінки за сьогодні (з додатку й із віджета). */
        fun today(d: SharedPreferences): JSONObject {
            val j = try { JSONObject(d.getString("d_today", "") ?: "") } catch (e: Exception) { JSONObject() }
            return if (System.currentTimeMillis() - j.optLong("t", 0L) < TODAY_MS) j else JSONObject()
        }
        const val MERGE_MS = 15 * 60 * 1000L
        const val ROWS = 4
        val FACES = arrayOf("", "😣", "🙁", "😐", "🙂", "😄")
        val ROW = intArrayOf(R.id.d_row0, R.id.d_row1, R.id.d_row2, R.id.d_row3)
        val LBL = intArrayOf(R.id.d_l0, R.id.d_l1, R.id.d_l2, R.id.d_l3)
        val CELL = arrayOf(
            intArrayOf(0, R.id.d_r0_1, R.id.d_r0_2, R.id.d_r0_3, R.id.d_r0_4, R.id.d_r0_5),
            intArrayOf(0, R.id.d_r1_1, R.id.d_r1_2, R.id.d_r1_3, R.id.d_r1_4, R.id.d_r1_5),
            intArrayOf(0, R.id.d_r2_1, R.id.d_r2_2, R.id.d_r2_3, R.id.d_r2_4, R.id.d_r2_5),
            intArrayOf(0, R.id.d_r3_1, R.id.d_r3_2, R.id.d_r3_3, R.id.d_r3_4, R.id.d_r3_5),
        )

        fun rows(d: SharedPreferences): List<String> {
            val r = (d.getString("d_rows", "") ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() }
            return (if (r.isEmpty()) listOf("well", "mood") else r).take(ROWS)
        }

        /** Вибір у поточному записі (15 хв): {"well":4,"headache":2}. */
        fun selection(d: SharedPreferences): JSONObject {
            if (System.currentTimeMillis() - d.getLong("d_last_ms", 0L) >= MERGE_MS) return JSONObject()
            return try { JSONObject(d.getString("d_sel", "") ?: "") } catch (e: Exception) { JSONObject() }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == EXPAND || intent.action == COLLAPSE) {
            val d = HomeWidgetPlugin.getData(context)
            d.edit().putLong("d_exp_t", if (intent.action == EXPAND) System.currentTimeMillis() else 0L).apply()
            refresh(context, d)
            return
        }
        if (intent.action != SET) {
            super.onReceive(context, intent)
            return
        }
        val key = intent.getStringExtra("key") ?: "well"
        val v = intent.getIntExtra("v", 0)
        if (v !in 1..5) return
        val d = HomeWidgetPlugin.getData(context)
        val now = System.currentTimeMillis()
        val lastTs = d.getLong("d_last_ms", 0L)
        var sel = selection(d)
        // доповнюємо той самий запис, якщо цієї шкали в ньому ще не було
        val merge = sel.length() > 0 && !sel.has(key)
        if (!merge) sel = JSONObject()
        sel.put(key, v)
        val tsMs = if (merge) lastTs else now
        val hhmm = android.text.format.DateFormat.format("HH:mm", tsMs).toString()
        val face = FACES[if (sel.has("well")) sel.getInt("well") else v]
        val td = today(d)
        for (k in sel.keys()) td.put(k, sel.getInt(k))
        td.put("t", now)
        // оцінили всі шкали — згорнути до смужок
        val all = rows(d).all { sel.has(it) }
        d.edit()
            .putLong("d_last_ms", tsMs)
            .putString("d_today", td.toString())
            .putLong("d_exp_t", if (all) 0L else now)
            .putString("d_sel", sel.toString())
            .putString("d_last", "$face $hhmm · надсилаю…")
            .apply()
        refresh(context, d)

        val body = body(sel, d, tsMs)
        val url = d.getString("d_url", "") ?: ""
        val auth = d.getString("d_auth", "") ?: ""
        val lastId = if (merge) d.getLong("d_last_id", 0L) else 0L
        val pending = goAsync()
        Thread {
            var status: String
            try {
                if (url.isEmpty()) throw IllegalStateException("no server")
                val id = if (lastId > 0) send("$url/$lastId", "PUT", auth, body) else send(url, "POST", auth, body)
                if (lastId == 0L) d.edit().putLong("d_last_id", id).apply()
                status = "✓"
            } catch (e: Exception) {
                // у чергу як новий запис; якщо доповнювали запис — лише цю шкалу
                val q = if (lastId > 0) body(JSONObject().put(key, v), d, tsMs) else body
                val old = d.getString("d_queue", "") ?: ""
                d.edit().putString("d_queue", (if (old.isEmpty()) "" else old + "\n") + q.toString())
                    .putLong("d_last_id", 0L).apply()
                status = if (url.isEmpty()) "відкрийте додаток" else "у черзі"
            }
            // погано — підказати, що причину можна вказати в додатку (там одне коротке питання)
            if (v <= 2) status += " · тап — що вплинуло?"
            d.edit().putString("d_last", "$face $hhmm $status").apply()
            refresh(context, d)
            pending.finish()
        }.start()
    }

    private fun body(sel: JSONObject, d: SharedPreferences, tsMs: Long): JSONObject {
        val scores = JSONObject()
        for (k in sel.keys()) if (k != "well" && k != "mood") scores.put(k, sel.getInt(k))
        return JSONObject()
            .put("well", if (sel.has("well")) sel.getInt("well") else JSONObject.NULL)
            .put("mood", if (sel.has("mood")) sel.getInt("mood") else JSONObject.NULL)
            .put("scores", scores)
            .put("tags", JSONArray())
            .put("note", "")
            .put("person", d.getString("d_person", "") ?: "")
            .put("ts", tsMs / 1000)
            .put("tz", TimeZone.getDefault().getOffset(tsMs) / 60000)
            .put("src", "widget")
    }

    /** HTTP-запит; повертає id запису (для POST) або 0. */
    private fun send(url: String, method: String, auth: String, body: JSONObject): Long {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = method
            c.connectTimeout = 4000
            c.readTimeout = 5000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            if (auth.isNotEmpty()) c.setRequestProperty("Authorization", auth)
            c.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = c.responseCode
            if (code != 200) throw IllegalStateException("HTTP $code")
            val txt = c.inputStream.bufferedReader().use { it.readText() }
            return try { JSONObject(txt).optLong("id", 0L) } catch (e: Exception) { 0L }
        } finally {
            c.disconnect()
        }
    }

    private fun refresh(context: Context, d: SharedPreferences) {
        val mgr = AppWidgetManager.getInstance(context)
        onUpdate(context, mgr, mgr.getAppWidgetIds(ComponentName(context, DiaryWidget::class.java)), d)
    }

    private fun action(context: Context, act: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            code,
            Intent(context, DiaryWidget::class.java).setAction(act),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun tap(context: Context, row: Int, key: String, v: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            7600 + row * 10 + v,
            Intent(context, DiaryWidget::class.java).setAction(SET).putExtra("key", key).putExtra("v", v),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val rows = rows(widgetData)
        val sel = selection(widgetData)
        val tip = widgetData.getString("d_tip", "") ?: ""
        val risk = widgetData.getString("d_risk", "") ?: ""
        val riskColor = when ((widgetData.getString("d_risk_lvl", "0") ?: "0").toIntOrNull() ?: 0) {
            3 -> 0xFFFF8A80.toInt()
            2 -> 0xFFFFD180.toInt()
            else -> 0xE6FFFFFF.toInt()
        }
        val expanded = System.currentTimeMillis() - widgetData.getLong("d_exp_t", 0L) < EXPAND_MS
        val td = today(widgetData)
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.diary_widget)
            v.setTextViewText(R.id.d_last, widgetData.getString("d_last", ""))
            v.setViewVisibility(R.id.d_compact, if (expanded) View.GONE else View.VISIBLE)
            v.setViewVisibility(R.id.d_full, if (expanded) View.VISIBLE else View.GONE)
            v.setTextViewText(R.id.d_title, if (expanded) "💚 Як ви?  ▲" else "💚 Як ви?")
            // смужки: сьогоднішні оцінки обраних шкал
            for (r in 0 until ROWS) {
                if (r >= rows.size) {
                    v.setViewVisibility(BAR[r], View.GONE)
                    continue
                }
                val key = rows[r]
                val value = td.optInt(key, 0)
                v.setViewVisibility(BAR[r], View.VISIBLE)
                val def = when (key) { "well" -> "Самопочуття"; "mood" -> "Настрій"; else -> key }
                v.setTextViewText(BAR_L[r], widgetData.getString("d_l$r", def) ?: def)
                v.setProgressBar(BAR_P[r], 5, value.coerceIn(0, 5), false)
                v.setTextViewText(BAR_V[r], word(key, value))
            }
            v.setTextViewText(R.id.d_hint, if (td.length() == 0) "Сьогодні ще не відмічено — торкніться" else "Торкніться, щоб оцінити")
            v.setOnClickPendingIntent(R.id.d_compact, action(context, EXPAND, 7690))
            v.setOnClickPendingIntent(R.id.d_head, if (expanded) action(context, COLLAPSE, 7691)
                else HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://diary")))
            for (r in 0 until ROWS) {
                if (r >= rows.size) {
                    v.setViewVisibility(ROW[r], View.GONE)
                    continue
                }
                val key = rows[r]
                val chosen = if (sel.has(key)) sel.getInt(key) else 0
                v.setViewVisibility(ROW[r], View.VISIBLE)
                val def = when (key) { "well" -> "Самопочуття"; "mood" -> "Настрій"; else -> key }
                v.setTextViewText(LBL[r], widgetData.getString("d_l$r", def) ?: def)
                for (i in 1..5) {
                    v.setInt(CELL[r][i], "setBackgroundResource", if (i == chosen) R.drawable.wchip_sel else R.drawable.wchip)
                    v.setOnClickPendingIntent(CELL[r][i], tap(context, r, key, i))
                }
            }
            v.setTextViewText(R.id.d_risk, risk)
            v.setTextColor(R.id.d_risk, riskColor)
            v.setViewVisibility(R.id.d_risk, if (risk.isEmpty()) View.GONE else View.VISIBLE)
            v.setOnClickPendingIntent(
                R.id.d_risk,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://diary")),
            )
            v.setTextViewText(R.id.d_tip, tip)
            v.setViewVisibility(R.id.d_tip, if (tip.isEmpty()) View.GONE else View.VISIBLE)
            v.setOnClickPendingIntent(
                R.id.d_tip,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://diary")),
            )
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
