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
import java.util.Calendar
import java.util.TimeZone

/** Віджет «Як ви?» — щоденник самопочуття (сервер /api/<id>/diary).
 *  Смужки — останні оцінки за сьогодні (d_today: {"well":4,"headache":5,"t":ms}), рядок ліків за сьогодні
 *  (d_meds_day: {"day":"2026-12-20","items":[{"e":"💊","n":"Від болю","t":"13:10"}]}).
 *  Тап по смужках — вікно швидкої оцінки з повзунками (DiaryQuickActivity), 💊 — те саме вікно одразу на ліках.
 *  Рядки — шкали, які людина обрала в налаштуваннях щоденника (Dart пише d_rows = "well,headache,sleep"
 *  і підписи d_l0..d_l3): well/mood — поля запису, решта — scores {key: 1..5}, 5 = добре.
 *  Вікно надсилає готовий запис сюди (SAVE, extra "body"): POST на сервер (d_url, d_auth), кожна відмітка —
 *  окремий запис зі своїм часом. Без мережі — рядок JSON у d_queue, додаток дошле пізніше (Diary.flush). */
class DiaryWidget : HomeWidgetProvider() {
    companion object {
        const val SAVE = "com.akustik13.airstation_app.DIARY_SAVE"
        const val TODAY_MS = 18 * 3600 * 1000L
        const val ROWS = 4
        val PAIN = arrayOf("", "Дуже сильно", "Сильно", "Помірно", "Ледь", "Немає")
        val QUALITY = arrayOf("", "Жахливо", "Погано", "Так собі", "Добре", "Чудово")
        val WORDS = arrayOf("", "Дуже погано", "Погано", "Нормально", "Добре", "Чудово")
        val FACES = arrayOf("", "😣", "🙁", "😐", "🙂", "😄")
        val BAR = intArrayOf(R.id.d_s0, R.id.d_s1, R.id.d_s2, R.id.d_s3)
        val BAR_L = intArrayOf(R.id.d_sl0, R.id.d_sl1, R.id.d_sl2, R.id.d_sl3)
        val BAR_P = intArrayOf(R.id.d_sp0, R.id.d_sp1, R.id.d_sp2, R.id.d_sp3)
        val BAR_V = intArrayOf(R.id.d_sv0, R.id.d_sv1, R.id.d_sv2, R.id.d_sv3)

        /** Ліки за замовчуванням (Dart може передати свій список у d_meds_list: "m_pain|💊|Від болю\n…"). */
        val MEDS = listOf(
            Triple("m_pain", "💊", "Від болю"),
            Triple("m_pressure", "🩺", "Від тиску"),
            Triple("m_allergy", "🌿", "Від алергії"),
            Triple("m_sleep", "🌙", "Снодійне, заспокійливе"),
            Triple("m_other", "💉", "Інші ліки"),
        )
        val ACTS = listOf(
            Triple("a_gym", "🏋️", "Спортзал"),
            Triple("a_run", "🚴", "Біг, велосипед"),
            Triple("a_walk", "🚶", "Прогулянка"),
            Triple("a_swim", "🏊", "Плавання"),
            Triple("a_yoga", "🧘", "Йога, розтяжка"),
            Triple("a_sauna", "🧖", "Сауна, лазня"),
            Triple("a_physical", "🛠️", "Фізична робота, сад"),
            Triple("a_desk", "💻", "Робота за комп'ютером"),
            Triple("a_trip", "🚗", "Дорога, поїздка"),
            Triple("a_party", "🎉", "Гості, свято"),
        )

        fun word(key: String, v: Int): String = when {
            v !in 1..5 -> "—"
            key == "well" || key == "mood" -> WORDS[v]
            key == "sleep" -> QUALITY[v]
            else -> PAIN[v]
        }

        fun label(d: SharedPreferences, r: Int, key: String): String {
            val def = when (key) { "well" -> "🙂 Самопочуття"; "mood" -> "😊 Настрій"; else -> key }
            return d.getString("d_l$r", def) ?: def
        }

        fun rows(d: SharedPreferences): List<String> {
            val r = (d.getString("d_rows", "") ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() }
            return (if (r.isEmpty()) listOf("well", "mood") else r).take(ROWS)
        }

        fun meds(d: SharedPreferences): List<Triple<String, String, String>> = list(d, "d_meds_list", "m_", MEDS)

        /** Активності («Чим займалися?», a_*): Dart пише d_acts_list у тому ж форматі. */
        fun acts(d: SharedPreferences): List<Triple<String, String, String>> = list(d, "d_acts_list", "a_", ACTS)

        private fun list(d: SharedPreferences, key: String, prefix: String, def: List<Triple<String, String, String>>) =
            (d.getString(key, "") ?: "").split("\n").mapNotNull {
                val p = it.split("|")
                if (p.size >= 3 && p[0].startsWith(prefix)) Triple(p[0], p[1], p[2]) else null
            }.ifEmpty { def }

        /** Останні оцінки за сьогодні (з додатку й із віджета). */
        fun today(d: SharedPreferences): JSONObject {
            val j = try { JSONObject(d.getString("d_today", "") ?: "") } catch (e: Exception) { JSONObject() }
            return if (System.currentTimeMillis() - j.optLong("t", 0L) < TODAY_MS && sameDay(j.optLong("t", 0L))) j else JSONObject()
        }

        fun dayKey(ms: Long): String = android.text.format.DateFormat.format("yyyy-MM-dd", ms).toString()

        private fun sameDay(ms: Long): Boolean = dayKey(ms) == dayKey(System.currentTimeMillis())

        /** Ліки, відмічені сьогодні: [{"e":"💊","n":"Від болю","t":"13:10"}]. */
        fun medsToday(d: SharedPreferences): JSONArray {
            val j = try { JSONObject(d.getString("d_meds_day", "") ?: "") } catch (e: Exception) { JSONObject() }
            return if (j.optString("day") == dayKey(System.currentTimeMillis())) (j.optJSONArray("items") ?: JSONArray()) else JSONArray()
        }

        fun medsLine(items: JSONArray): String {
            val parts = ArrayList<String>()
            for (i in 0 until items.length()) {
                val o = items.optJSONObject(i) ?: continue
                parts.add("${o.optString("e")} ${o.optString("n")} ${o.optString("t")}")
            }
            return parts.joinToString(" · ")
        }

        /** Запис з вікна: оновити смужки й ліки за сьогодні (одразу, ще до відповіді сервера). */
        fun remember(d: SharedPreferences, body: JSONObject) {
            val tsMs = body.optLong("ts", System.currentTimeMillis() / 1000) * 1000
            if (!sameDay(tsMs)) return
            val td = today(d)
            val scores = body.optJSONObject("scores") ?: JSONObject()
            for (k in listOf("well", "mood")) if (!body.isNull(k) && body.has(k)) td.put(k, body.getInt(k))
            for (k in scores.keys()) td.put(k, scores.getInt(k))
            td.put("t", System.currentTimeMillis())
            val tags = body.optJSONArray("tags") ?: JSONArray()
            val items = medsToday(d)
            val hhmm = android.text.format.DateFormat.format("HH:mm", tsMs).toString()
            val all = meds(d)
            for (i in 0 until tags.length()) {
                val m = all.firstOrNull { it.first == tags.optString(i) } ?: continue
                items.put(JSONObject().put("k", m.first).put("e", m.second).put("n", m.third).put("t", hhmm).put("ms", tsMs))
            }
            // за часом прийому
            val sorted = (0 until items.length()).mapNotNull { items.optJSONObject(it) }.sortedBy { it.optString("t") }
            d.edit()
                .putString("d_today", td.toString())
                .putString("d_meds_day", JSONObject().put("day", dayKey(tsMs)).put("items", JSONArray(sorted)).toString())
                .apply()
        }

        fun refresh(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, DiaryWidget::class.java))
            if (ids.isNotEmpty()) {
                context.sendBroadcast(
                    Intent(context, DiaryWidget::class.java)
                        .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
                )
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != SAVE) {
            super.onReceive(context, intent)
            return
        }
        val body = try { JSONObject(intent.getStringExtra("body") ?: "") } catch (e: Exception) { return }
        val d = HomeWidgetPlugin.getData(context)
        val tsMs = body.optLong("ts", System.currentTimeMillis() / 1000) * 1000
        val hhmm = android.text.format.DateFormat.format("HH:mm", tsMs).toString()
        val scores = body.optJSONObject("scores") ?: JSONObject()
        val first = when {
            body.has("well") && !body.isNull("well") -> body.getInt("well")
            body.has("mood") && !body.isNull("mood") -> body.getInt("mood")
            scores.length() > 0 -> scores.getInt(scores.keys().next())
            else -> 0
        }
        val tags = body.optJSONArray("tags") ?: JSONArray()
        val onlyAct = (0 until tags.length()).none { tags.optString(it).startsWith("m_") }
        val face = if (first in 1..5) FACES[first] else if (onlyAct) "🏃" else "💊"
        var low = first in 1..2
        for (k in scores.keys()) if (scores.getInt(k) <= 2) low = true
        remember(d, body)
        d.edit().putString("d_last", "$face $hhmm · надсилаю…").apply()
        refresh(context, d)

        val url = d.getString("d_url", "") ?: ""
        val auth = d.getString("d_auth", "") ?: ""
        val pending = goAsync()
        Thread {
            var status: String
            try {
                if (url.isEmpty()) throw IllegalStateException("no server")
                send(url, auth, body)
                status = "✓"
            } catch (e: Exception) {
                val old = d.getString("d_queue", "") ?: ""
                d.edit().putString("d_queue", (if (old.isEmpty()) "" else old + "\n") + body.toString()).apply()
                status = if (url.isEmpty()) "відкрийте додаток" else "у черзі"
            }
            // погано — підказати, що причину можна вказати в додатку (там одне коротке питання)
            if (low) status += " · тап — що вплинуло?"
            d.edit().putString("d_last", "$face $hhmm $status").apply()
            refresh(context, d)
            pending.finish()
        }.start()
    }

    /** POST запису; кидає виняток, якщо сервер не прийняв. */
    private fun send(url: String, auth: String, body: JSONObject) {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = "POST"
            c.connectTimeout = 4000
            c.readTimeout = 5000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            if (auth.isNotEmpty()) c.setRequestProperty("Authorization", auth)
            c.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = c.responseCode
            if (code != 200) throw IllegalStateException("HTTP $code")
            c.inputStream.bufferedReader().use { it.readText() }
        } finally {
            c.disconnect()
        }
    }

    private fun refresh(context: Context, d: SharedPreferences) {
        val mgr = AppWidgetManager.getInstance(context)
        onUpdate(context, mgr, mgr.getAppWidgetIds(ComponentName(context, DiaryWidget::class.java)), d)
    }

    private fun quick(context: Context, meds: Boolean): PendingIntent =
        PendingIntent.getActivity(
            context,
            if (meds) 7681 else 7680,
            Intent(context, DiaryQuickActivity::class.java)
                .putExtra("meds", meds)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val rows = rows(widgetData)
        val tip = widgetData.getString("d_tip", "") ?: ""
        val risk = widgetData.getString("d_risk", "") ?: ""
        val riskColor = when ((widgetData.getString("d_risk_lvl", "0") ?: "0").toIntOrNull() ?: 0) {
            3 -> 0xFFFF8A80.toInt()
            2 -> 0xFFFFD180.toInt()
            else -> 0xE6FFFFFF.toInt()
        }
        val td = today(widgetData)
        val medsLine = medsLine(medsToday(widgetData))
        val diary = HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://diary"))
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.diary_widget)
            v.setTextViewText(R.id.d_last, widgetData.getString("d_last", ""))
            v.setTextViewText(R.id.d_title, "💚 Як ви?")
            // смужки: сьогоднішні оцінки обраних шкал
            for (r in 0 until ROWS) {
                if (r >= rows.size) {
                    v.setViewVisibility(BAR[r], View.GONE)
                    continue
                }
                val key = rows[r]
                val value = td.optInt(key, 0)
                v.setViewVisibility(BAR[r], View.VISIBLE)
                v.setTextViewText(BAR_L[r], label(widgetData, r, key))
                v.setProgressBar(BAR_P[r], 5, value.coerceIn(0, 5), false)
                v.setTextViewText(BAR_V[r], if (value in 1..5) "${FACES[value]} ${word(key, value)}" else "—")
            }
            v.setTextViewText(R.id.d_meds, medsLine)
            v.setViewVisibility(R.id.d_meds, if (medsLine.isEmpty()) View.GONE else View.VISIBLE)
            v.setTextViewText(
                R.id.d_hint,
                if (td.length() == 0) "Сьогодні ще не відмічено — торкніться й потягніть повзунок" else "Торкніться — нова відмітка (час запам'ятаю)",
            )
            v.setOnClickPendingIntent(R.id.d_compact, quick(context, false))
            v.setOnClickPendingIntent(R.id.d_pill, quick(context, true))
            v.setOnClickPendingIntent(R.id.d_head, diary)
            v.setTextViewText(R.id.d_risk, risk)
            v.setTextColor(R.id.d_risk, riskColor)
            v.setViewVisibility(R.id.d_risk, if (risk.isEmpty()) View.GONE else View.VISIBLE)
            v.setOnClickPendingIntent(R.id.d_risk, diary)
            v.setTextViewText(R.id.d_tip, tip)
            v.setViewVisibility(R.id.d_tip, if (tip.isEmpty()) View.GONE else View.VISIBLE)
            v.setOnClickPendingIntent(R.id.d_tip, diary)
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
