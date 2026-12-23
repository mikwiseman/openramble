package com.waiwai.openramble.system

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.LabelCase

class DictationWidgetProvider : AppWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        // The device's language or the app's own language changed.
        if (intent.action == Intent.ACTION_LOCALE_CHANGED) refresh(context) else super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        draw(context, appWidgetManager, appWidgetIds)
    }

    companion object {
        /** Redraws every placed widget, so it says what the app does now, in the language the app is in now. */
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, DictationWidgetProvider::class.java))
            if (ids.isNotEmpty()) draw(context, manager, ids)
        }

        private fun draw(context: Context, manager: AppWidgetManager, ids: IntArray) {
            // The home screen draws the widget in the device's language. The
            // word and the side the dot sits on are set here, so they follow
            // the language chosen in the app.
            val strings = AppLanguage.localized(context)
            val container = (context.applicationContext as? OpenRambleApp)?.container
            val recording = container?.dictation?.ui?.value?.isRecording == true
            // A widget can stay as it was drawn after Android has ended the app, so its tap says what it shows.
            val pending = PendingIntent.getActivity(
                context,
                501,
                if (recording) MainActivity.stopDictationIntent(context) else MainActivity.startDictationIntent(context),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val voiceLockOn = container?.settings?.state?.value?.voiceLockEnabled == true &&
                container.dictation.voiceLock.knowsVoice
            val label = LabelCase.text(
                strings.getString(if (recording) R.string.action_stop else R.string.tile_label),
            )
            val subtitle = when {
                recording -> strings.getString(R.string.first_run_sign_listening)
                voiceLockOn -> strings.getString(R.string.stage_voice_lock_on)
                else -> strings.getString(R.string.app_name)
            }
            val direction = strings.resources.configuration.layoutDirection
            for (widgetId in ids) {
                val views = RemoteViews(context.packageName, R.layout.widget_dictate)
                views.setTextViewText(R.id.widget_label, label)
                views.setTextViewText(R.id.widget_subtitle, subtitle)
                views.setInt(R.id.widget_root, "setLayoutDirection", direction)
                views.setOnClickPendingIntent(R.id.widget_root, pending)
                manager.updateAppWidget(widgetId, views)
            }
        }
    }
}
