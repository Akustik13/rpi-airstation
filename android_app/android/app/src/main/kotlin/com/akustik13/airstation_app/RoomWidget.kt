package com.akustik13.airstation_app

import android.app.Activity
import android.app.AlertDialog
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider

/** Віджет «Одна кімната» 2×2: яку саме, вибирають, коли ставлять його (r_sel_<id> = id кімнати, r_nam_<id> — її назва).
 *  Можна поставити кілька поруч. Тап — кімната в додатку; якщо кімнати вже немає — вибрати іншу.
 *  «Зі мною» (id @me) — брелок, де б людина не була: числа й час, коли телефон його чув. */
class RoomWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val d = RoomsData(widgetData)
        for (id in appWidgetIds) appWidgetManager.updateAppWidget(id, build(context, d, widgetData, id))
    }

    fun build(context: Context, d: RoomsData, data: SharedPreferences, id: Int): RemoteViews {
        val v = RemoteViews(context.packageName, R.layout.room_widget)
        // Android оновлює ті самі view: значки попередньої кімнати самі не зникнуть
        for (x in intArrayOf(R.id.rt_wx, R.id.rt_bat, R.id.rt_bat_t, R.id.rt_si)) v.setViewVisibility(x, View.GONE)
        val sel = data.getString("r_sel_$id", "") ?: ""
        val r = if (sel == RoomsData.ME) d.me else d.rooms.firstOrNull { it.id == sel }
        if (r != null && r.isMe) {
            d.bind(context, v, r, hasSub = true)
            v.setTextViewText(R.id.rt_time, d.meTimeShort)
            v.setTextColor(R.id.rt_time, if (d.meStale) RoomsData.YELLOW else RoomsData.MUTED)
            return v
        }
        if (r != null) {
            d.bind(context, v, r, hasSub = true)
            v.setTextViewText(R.id.rt_time, if (d.stale) d.time else "")
            v.setTextColor(R.id.rt_time, RoomsData.YELLOW)
            return v
        }
        v.setTextViewText(R.id.rt_name, data.getString("r_nam_$id", "") ?: "")
        if (sel == RoomsData.ME) v.setImageViewResource(R.id.rt_icon, R.drawable.wi_key)
        v.setInt(R.id.rt_icon, "setColorFilter", RoomsData.MUTED)
        v.setTextViewText(R.id.rt_val, "—")
        v.setTextColor(R.id.rt_val, RoomsData.DIM)
        v.setTextViewText(R.id.rt_val2, "")
        v.setTextViewText(R.id.rt_time, "")
        v.setTextViewText(R.id.rt_sub, if (sel == RoomsData.ME) "Брелок ще не чули" else "Виберіть кімнату")
        v.setTextColor(R.id.rt_sub, RoomsData.MUTED)
        v.setOnClickPendingIntent(
            R.id.rt_root,
            PendingIntent.getActivity(
                context,
                id,
                Intent(context, RoomWidgetConfig::class.java)
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                    .setData(Uri.parse("airstation://roomcfg/$id"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ),
        )
        return v
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        val e = HomeWidgetPlugin.getData(context).edit()
        for (id in appWidgetIds) e.remove("r_sel_$id").remove("r_nam_$id")
        e.apply()
        super.onDeleted(context, appWidgetIds)
    }
}

/** Вікно «Яку кімнату показувати»: з'являється, коли ставлять віджет, і з його меню «Змінити». */
class RoomWidgetConfig : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val id = intent?.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
            ?: AppWidgetManager.INVALID_APPWIDGET_ID
        val result = Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
        setResult(RESULT_CANCELED, result)
        if (id == AppWidgetManager.INVALID_APPWIDGET_ID) {
            finish()
            return
        }
        val data = HomeWidgetPlugin.getData(this)
        val d = RoomsData(data)
        // брелок є — першим «Зі мною»: його дані, де б людина не була
        val rooms = listOfNotNull(d.me) + d.rooms
        val b = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Яку кімнату показувати")
            .setOnCancelListener { finish() }
        if (rooms.isEmpty()) {
            b.setMessage("Кімнат ще немає. Відкрийте додаток, дочекайтеся даних і поставте віджет знову.")
                .setPositiveButton(android.R.string.ok) { _, _ -> finish() }
        } else {
            val cur = rooms.indexOfFirst { it.id == data.getString("r_sel_$id", "") }
            val names = rooms.map { if (it.isMe) "${it.name} (брелок)" else it.name }
            b.setSingleChoiceItems(names.toTypedArray(), cur) { dialog, i ->
                data.edit().putString("r_sel_$id", rooms[i].id).putString("r_nam_$id", rooms[i].name).commit()
                RoomWidget().onUpdate(this, AppWidgetManager.getInstance(this), intArrayOf(id), data)
                setResult(RESULT_OK, result)
                dialog.dismiss()
                finish()
            }.setNegativeButton(android.R.string.cancel) { _, _ -> finish() }
        }
        b.show()
    }
}
