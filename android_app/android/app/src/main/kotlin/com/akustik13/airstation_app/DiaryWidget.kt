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

/** Віджет «Як ви?» — щоденник самопочуття одним дотиком (сервер v6.91, /api/<id>/diary).
 *  Тап по смайлу самопочуття чи настрою — запис іде одразу на сервер (адресу й логін пише Dart:
 *  d_url, d_auth, d_person). Другий смайл протягом 15 хв доповнює той самий запис (PUT).
 *  Без мережі — рядок JSON у d_queue, додаток дошле пізніше (Diary.flush).
 *  Тап по заголовку/підказці — сторінка «Самопочуття» (airstation://diary). */
class DiaryWidget : HomeWidgetProvider() {
    companion object {
        const val SET = "com.akustik13.airstation_app.DIARY_SET"
        const val MERGE_MS = 15 * 60 * 1000L
        val FACES = arrayOf("", "😣", "🙁", "😐", "🙂", "😄")
        val WELL = intArrayOf(0, R.id.d_w1, R.id.d_w2, R.id.d_w3, R.id.d_w4, R.id.d_w5)
        val MOOD = intArrayOf(0, R.id.d_m1, R.id.d_m2, R.id.d_m3, R.id.d_m4, R.id.d_m5)
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != SET) {
            super.onReceive(context, intent)
            return
        }
        val kind = intent.getStringExtra("kind") ?: "well"
        val v = intent.getIntExtra("v", 0)
        if (v !in 1..5) return
        val d = HomeWidgetPlugin.getData(context)
        val now = System.currentTimeMillis()
        val lastTs = d.getLong("d_last_ms", 0L)
        val recent = now - lastTs < MERGE_MS
        var well = if (recent) d.getInt("d_sel_w", 0) else 0
        var mood = if (recent) d.getInt("d_sel_m", 0) else 0
        // доповнюємо той самий запис, якщо цього показника в ньому ще не було
        val merge = recent && (if (kind == "well") well == 0 else mood == 0)
        if (!merge) {
            well = 0
            mood = 0
        }
        if (kind == "well") well = v else mood = v
        val tsMs = if (merge) lastTs else now
        val hhmm = android.text.format.DateFormat.format("HH:mm", tsMs).toString()
        val face = FACES[if (well > 0) well else mood]
        d.edit()
            .putLong("d_last_ms", tsMs)
            .putInt("d_sel_w", well)
            .putInt("d_sel_m", mood)
            .putString("d_last", "$face $hhmm · надсилаю…")
            .apply()
        refresh(context, d)

        val body = JSONObject()
            .put("well", if (well > 0) well else JSONObject.NULL)
            .put("mood", if (mood > 0) mood else JSONObject.NULL)
            .put("tags", JSONArray())
            .put("note", "")
            .put("person", d.getString("d_person", "") ?: "")
            .put("ts", tsMs / 1000)
            .put("tz", TimeZone.getDefault().getOffset(tsMs) / 60000)
            .put("src", "widget")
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
                // у чергу (як новий запис); якщо доповнювали запис — лише цей показник
                val q = if (lastId > 0) JSONObject(body.toString()).put(if (kind == "well") "mood" else "well", JSONObject.NULL) else body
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

    private fun tap(context: Context, kind: String, v: Int): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            (if (kind == "well") 7600 else 7610) + v,
            Intent(context, DiaryWidget::class.java).setAction(SET).putExtra("kind", kind).putExtra("v", v),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val recent = System.currentTimeMillis() - widgetData.getLong("d_last_ms", 0L) < MERGE_MS
        val selW = if (recent) widgetData.getInt("d_sel_w", 0) else 0
        val selM = if (recent) widgetData.getInt("d_sel_m", 0) else 0
        val tip = widgetData.getString("d_tip", "") ?: ""
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.diary_widget)
            v.setTextViewText(R.id.d_last, widgetData.getString("d_last", ""))
            for (i in 1..5) {
                v.setInt(WELL[i], "setBackgroundResource", if (i == selW) R.drawable.wchip_sel else R.drawable.wchip)
                v.setInt(MOOD[i], "setBackgroundResource", if (i == selM) R.drawable.wchip_sel else R.drawable.wchip)
                v.setOnClickPendingIntent(WELL[i], tap(context, "well", i))
                v.setOnClickPendingIntent(MOOD[i], tap(context, "mood", i))
            }
            v.setTextViewText(R.id.d_tip, tip)
            v.setViewVisibility(R.id.d_tip, if (tip.isEmpty()) View.GONE else View.VISIBLE)
            v.setOnClickPendingIntent(
                R.id.d_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://diary")),
            )
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
