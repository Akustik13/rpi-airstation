package com.akustik13.airstation_app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import io.flutter.embedding.android.FlutterFragmentActivity

// FragmentActivity — для вікна дозволів Health Connect (плагін health); решті плагінів байдуже
class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        serviceTap(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        serviceTap(intent)
        super.onNewIntent(intent)
    }

    /** Тап по сповіщенню фонової служби («Де я» записує / на зв'язку): плагін служби лише відкриває додаток, а
     *  адресу сторінки (notificationInitialRoute) кладе в "route". Передаємо її тим самим шляхом, що й тап по
     *  віджету, — main.dart відкриє потрібну сторінку і з закритого, і зі згорнутого додатка. */
    private fun serviceTap(i: Intent?) {
        if (i?.getStringExtra("intentData") != "onNotificationPressed") return
        val to = i.getStringExtra("route") ?: return
        i.removeExtra("route")
        i.action = HomeWidgetLaunchIntent.HOME_WIDGET_LAUNCH_ACTION
        i.data = Uri.parse(to)
    }
}
