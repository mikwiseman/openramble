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
        val widgets = AppWidgetManager.getInstance(targetContext)
        // Android gets to know an app's widgets some time after it was installed, and on a busy phone that takes a while.
        val began = SystemClock.elapsedRealtime()
        fun isKnown() = widgets.getInstalledProvidersForPackage(targetContext.packageName, null).any { it.provider == widget }
        while (!isKnown() && SystemClock.elapsedRealtime() - began < 60_000) SystemClock.sleep(200)
        val said = "known: ${isKnown()}, after ${SystemClock.elapsedRealtime() - began} ms"
        val isPlaced = widgets.bindAppWidgetIdIfAllowed(id, widget)
        finish(if (isPlaced) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle().apply { putString("widget", said) })
    }
}
