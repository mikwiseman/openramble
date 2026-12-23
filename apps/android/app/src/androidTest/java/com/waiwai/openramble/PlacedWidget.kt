package com.waiwai.openramble

import android.app.Activity
import android.app.Instrumentation
import android.appwidget.AppWidgetHost
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.os.Bundle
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
        val isPlaced = AppWidgetManager.getInstance(targetContext).bindAppWidgetIdIfAllowed(id, widget)
        finish(if (isPlaced) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle())
    }
}
