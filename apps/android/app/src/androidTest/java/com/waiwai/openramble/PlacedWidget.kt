package com.waiwai.openramble

import android.app.Activity
import android.app.Instrumentation
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.os.Bundle
import android.os.SystemClock
import com.waiwai.openramble.system.DictationWidgetProvider

/** Puts the widget where a home screen would, and leaves it there. scripts/test-android-start.sh runs this. */
class PlacedWidget : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val id = AppWidgetHost(targetContext, 1).allocateAppWidgetId()
        val widget = ComponentName(targetContext, DictationWidgetProvider::class.java)
        val manager = AppWidgetManager.getInstance(targetContext)
        // The system learns of a new app's widget a little after the app, and a slow phone takes its time.
        val until = SystemClock.elapsedRealtime() + 30_000
        var isPlaced = manager.bindAppWidgetIdIfAllowed(id, widget)
        while (!isPlaced && SystemClock.elapsedRealtime() < until) {
            SystemClock.sleep(500)
            isPlaced = manager.bindAppWidgetIdIfAllowed(id, widget)
        }
        finish(if (isPlaced) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle())
    }
}
