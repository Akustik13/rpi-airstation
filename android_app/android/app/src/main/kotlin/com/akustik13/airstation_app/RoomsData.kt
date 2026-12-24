package com.akustik13.airstation_app

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/** Одна кімната з r_data. [index] — місце в списку: за ним додаток відкриває кімнату. */
class RoomRow(j: JSONObject, val index: Int) {
    val id: String = j.optString("id")
    val name: String = j.optString("name")
    val icon: String = j.optString("icon")
    val value: String = j.optString("v", "—")
    val value2: String = j.optString("v2")
    val color2: String = j.optString("c2")
    val sub: String = j.optString("sub")
    val subColor: String = j.optString("sc")
    val lost: Boolean = j.optBoolean("lost")

    /** Батарея сідає ([low]) і скільки лишилось: «3 дні», без прогнозу — «3%», або "". */
    val low: Boolean = j.optBoolean("low")
    val battery: String = j.optString("bat")

    /** Погода надворі (sun, rain, snow…) і що саме не так у кімнаті (dry, gas…): значки, "" — без значка. */
    val weather: String = j.optString("wx")
    val subIcon: String = j.optString("si")

    /** Коли дані, мс. */
    val ts: Long = j.optLong("ts")

    /** Лише «Зі мною»: тиск («1016 гПа») і чи людина не вдома (тоді «Кімнати» показують брелок першим). */
    val pressure: String = j.optString("p")
    val away: Boolean = j.optBoolean("away")
    val isMe: Boolean = id == RoomsData.ME
}

/** Дані віджетів «Кімнати» і «Одна кімната»: JSON r_data, який пише Dart (RoomsWidgetSync). Норми, слова й
 *  «немає зв'язку» вирішує Dart; тут лише показ і перевірка, чи самі дані не застаріли. */
class RoomsData(d: SharedPreferences) {
    private val j: JSONObject = try {
        JSONObject(d.getString("r_data", "") ?: "")
    } catch (e: Exception) {
        JSONObject()
    }
    val upd: Long = j.optLong("upd")
    val title: String = j.optString("title", "Кімнати")
    val titleColor: Int = color(j.optString("tc"), MUTED)

    /** Брелок: near — поруч, away — ні, "" — брелока немає. */
    val key: String = j.optString("key")
    val rooms: List<RoomRow> = j.optJSONArray("rooms")?.let { a ->
        (0 until a.length()).mapNotNull { i -> a.optJSONObject(i)?.let { RoomRow(it, i) } }
    } ?: emptyList()

    /** «Зі мною»: брелок (null — брелока немає). Коли людина не вдома ([RoomRow.away]) — першим у «Кімнатах». */
    val me: RoomRow? = j.optJSONObject("me")?.let { RoomRow(it, -1) }

    /** Віджет давно не оновлювався (немає інтернету, Android приспав додаток): числа вже не «зараз». */
    val stale: Boolean = upd > 0 && System.currentTimeMillis() - upd > STALE_MS
    val time: String = if (upd <= 0) "" else if (stale) "дані о ${hm(upd)}" else hm(upd)

    /** Брелок чули давно: у фоні телефон читає його раз на ~15 хв, тож «оновлено 11:00», а не «щойно». */
    val meStale: Boolean = me != null && (me.ts <= 0 || System.currentTimeMillis() - me.ts > STALE_MS)
    val meTime: String = when {
        me == null || me.ts <= 0 -> ""
        meStale -> "дані о ${hm(me.ts)}"
        else -> "оновлено ${hm(me.ts)}"
    }

    /** Те саме коротше — для вузького віджета 2×2: «о 11:00». */
    val meTimeShort: String = if (me == null || me.ts <= 0 || meStale) meTime else "о ${hm(me.ts)}"

    companion object {
        const val ME = "@me"
        const val STALE_MS = 45 * 60 * 1000L
        const val TEXT = 0xFFEEF3F9.toInt()
        const val MUTED = 0xFFA9B7C8.toInt()
        const val DIM = 0xFF8494A6.toInt()
        const val GREEN = 0xFF3DDC97.toInt()
        const val YELLOW = 0xFFF5C445.toInt()
        const val ORANGE = 0xFFFFA45C.toInt()
        const val RED = 0xFFF87171.toInt()

        fun color(s: String, def: Int): Int = try {
            if (s.isEmpty()) def else Color.parseColor(s)
        } catch (e: Exception) {
            def
        }

        /** «14:32» сьогодні, інакше «17.12». */
        fun hm(ms: Long): String {
            val now = Calendar.getInstance()
            val c = Calendar.getInstance().apply { timeInMillis = ms }
            val today = now.get(Calendar.YEAR) == c.get(Calendar.YEAR) &&
                now.get(Calendar.DAY_OF_YEAR) == c.get(Calendar.DAY_OF_YEAR)
            return SimpleDateFormat(if (today) "HH:mm" else "dd.MM", Locale.getDefault()).format(Date(ms))
        }

        fun icon(name: String): Int = when (name) {
            "sofa" -> R.drawable.wi_sofa
            "bed" -> R.drawable.wi_bed
            "bath" -> R.drawable.wi_bath
            "tree" -> R.drawable.wi_tree
            "kitchen" -> R.drawable.wi_kitchen
            "desk" -> R.drawable.wi_desk
            "child" -> R.drawable.wi_child
            "cottage" -> R.drawable.wi_cottage
            "garage" -> R.drawable.wi_garage
            "balcony" -> R.drawable.wi_balcony
            "plant" -> R.drawable.wi_plant
            "home" -> R.drawable.wi_home
            "key" -> R.drawable.wi_key
            else -> R.drawable.wi_room
        }

        fun weatherIcon(name: String): Int = when (name) {
            "sun" -> R.drawable.wx_sun
            "moon" -> R.drawable.wx_moon
            "part" -> R.drawable.wx_part
            "cloud" -> R.drawable.wx_cloud
            "fog" -> R.drawable.wx_fog
            "rain" -> R.drawable.wx_rain
            "snow" -> R.drawable.wx_snow
            "storm" -> R.drawable.wx_storm
            else -> 0
        }

        fun subIcon(name: String): Int = when (name) {
            "dry" -> R.drawable.wi_dry
            "wet" -> R.drawable.wi_wet
            "temp" -> R.drawable.wi_temp
            "gas" -> R.drawable.wi_gas
            "leaf" -> R.drawable.wi_leaf
            "dust" -> R.drawable.wi_dust
            else -> 0
        }

        fun open(context: Context, uri: String) =
            HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse(uri))
    }

    /** Значок [res] у [id] (0 — сховати); [tint] null — власні кольори малюнка. */
    private fun image(v: RemoteViews, id: Int, res: Int, tint: Int? = null) {
        v.setViewVisibility(id, if (res == 0) View.GONE else View.VISIBLE)
        if (res == 0) return
        v.setImageViewResource(id, res)
        if (tint != null) v.setInt(id, "setColorFilter", tint)
    }

    /** Заповнити плитку (rooms_tile, rooms_mini, room_widget — ті самі id). У rooms_mini немає рядка висновку,
     *  а червона батарея чи погода стає на місце значка кімнати: поруч із назвою їй вузько.
     *  «Зі мною» — зелений ключ (чути) чи сірий (давно не чули); без висновку про повітря — тиск. */
    fun bind(context: Context, v: RemoteViews, r: RoomRow, hasSub: Boolean) {
        if (r.isMe) {
            bindMe(context, v, r, hasSub)
            return
        }
        val old = r.lost || stale
        v.setTextViewText(R.id.rt_name, r.name)
        val wx = if (old) 0 else weatherIcon(r.weather)
        if (!hasSub && r.low) {
            image(v, R.id.rt_icon, R.drawable.wi_batt, RED)
        } else if (!hasSub && wx != 0) {
            image(v, R.id.rt_icon, wx)
        } else {
            image(v, R.id.rt_icon, if (r.lost) R.drawable.wi_off else icon(r.icon), if (r.lost) ORANGE else MUTED)
        }
        v.setTextViewText(R.id.rt_val, r.value)
        v.setTextColor(R.id.rt_val, if (old) DIM else TEXT)
        v.setTextViewText(R.id.rt_val2, r.value2)
        v.setTextColor(R.id.rt_val2, if (old) DIM else color(r.color2, MUTED))
        if (hasSub) {
            v.setTextViewText(R.id.rt_sub, r.sub)
            val c = if (r.lost) ORANGE else if (stale) DIM else color(r.subColor, MUTED)
            v.setTextColor(R.id.rt_sub, c)
            image(v, R.id.rt_si, if (r.lost) 0 else subIcon(r.subIcon), c)
            image(v, R.id.rt_wx, wx)
            image(v, R.id.rt_bat, if (r.low) R.drawable.wi_batt else 0, RED)
            v.setTextViewText(R.id.rt_bat_t, r.battery)
            v.setViewVisibility(R.id.rt_bat_t, if (r.low && r.battery.isNotEmpty()) View.VISIBLE else View.GONE)
        }
        v.setOnClickPendingIntent(R.id.rt_root, open(context, "airstation://room?i=${r.index}"))
    }

    private fun bindMe(context: Context, v: RemoteViews, r: RoomRow, hasSub: Boolean) {
        val old = meStale
        v.setTextViewText(R.id.rt_name, r.name)
        v.setImageViewResource(R.id.rt_icon, R.drawable.wi_key)
        v.setInt(R.id.rt_icon, "setColorFilter", if (old) DIM else GREEN)
        v.setTextViewText(R.id.rt_val, r.value)
        v.setTextColor(R.id.rt_val, if (old) DIM else TEXT)
        v.setTextViewText(R.id.rt_val2, r.value2)
        v.setTextColor(R.id.rt_val2, if (old) DIM else color(r.color2, MUTED))
        if (hasSub) {
            val sub = r.sub.ifEmpty { r.pressure }
            v.setTextViewText(R.id.rt_sub, sub)
            val c = if (old) DIM else if (r.sub.isEmpty()) MUTED else color(r.subColor, MUTED)
            v.setTextColor(R.id.rt_sub, c)
            image(v, R.id.rt_si, subIcon(r.subIcon), c)
        }
        v.setOnClickPendingIntent(R.id.rt_root, open(context, "airstation://withme"))
    }

    /** Широка плитка «Зі мною» (rooms_me): ключ, «оновлено 11:00», температура, вологість, тиск і висновок. */
    fun bindWide(context: Context, v: RemoteViews, r: RoomRow) {
        bindMe(context, v, r, hasSub = false)
        val old = meStale
        v.setTextViewText(R.id.rt_time, meTime)
        v.setTextColor(R.id.rt_time, if (old) YELLOW else MUTED)
        v.setTextViewText(R.id.rt_p, r.pressure)
        v.setTextColor(R.id.rt_p, if (old) DIM else MUTED)
        v.setViewVisibility(R.id.rt_p, if (r.pressure.isEmpty()) View.GONE else View.VISIBLE)
        v.setTextViewText(R.id.rt_sub, r.sub)
        val c = if (old) DIM else color(r.subColor, MUTED)
        v.setTextColor(R.id.rt_sub, c)
        image(v, R.id.rt_si, subIcon(r.subIcon), c)
        v.setViewVisibility(R.id.rt_sub, if (r.sub.isEmpty()) View.GONE else View.VISIBLE)
    }
}
