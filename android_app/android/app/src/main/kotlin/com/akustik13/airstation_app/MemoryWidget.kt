package com.akustik13.airstation_app

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.BitmapFactory
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider
import java.io.File

/** Віджет «Спогад дня»: обкладинка ранкового альбому + назва. Тап — перегляд альбому в додатку.
 *  Дані пише Dart (PhotoToday.pushWidget): m_img (файл), m_title, m_sub. */
class MemoryWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val path = widgetData.getString("m_img", "") ?: ""
        val bmp = try {
            if (path.isNotEmpty() && File(path).exists()) {
                val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, o)
                var s = 1
                while (o.outWidth / s > 800) s *= 2 // RemoteViews не любить великі картинки
                BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = s })
            } else null
        } catch (e: Exception) {
            null
        }
        for (id in appWidgetIds) {
            val v = RemoteViews(context.packageName, R.layout.memory_widget)
            if (bmp != null) {
                v.setImageViewBitmap(R.id.m_img, bmp)
                v.setViewVisibility(R.id.m_img, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.m_img, View.GONE)
            }
            v.setTextViewText(R.id.m_title, widgetData.getString("m_title", "Спогад дня"))
            v.setTextViewText(R.id.m_sub, widgetData.getString("m_sub", "Відкрийте додаток — підготую добірку"))
            v.setOnClickPendingIntent(
                R.id.m_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("airstation://morning")),
            )
            appWidgetManager.updateAppWidget(id, v)
        }
    }
}
