package com.akustik13.airstation_app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File

/** Картинка для віджета з файлу (графіки, фото дня), зменшена, щоб RemoteViews не відмовив. */
object WidgetImg {
    fun load(path: String?, maxW: Int = 800): Bitmap? = try {
        if (path.isNullOrEmpty() || !File(path).exists()) null else {
            val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, o)
            var s = 1
            while (o.outWidth / s > maxW) s *= 2
            BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = s })
        }
    } catch (e: Exception) {
        null
    }
}
