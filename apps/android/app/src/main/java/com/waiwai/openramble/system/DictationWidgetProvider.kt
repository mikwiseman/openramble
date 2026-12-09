package com.waiwai.openramble.system

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews
import com.waiwai.openramble.MainActivity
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
        /** Redraws every placed widget, so its word is in the language the app is in now. */
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, DictationWidgetProvider::class.java))
            if (ids.isNotEmpty()) draw(context, manager, ids)
        }

        private fun draw(context: Context, manager: AppWidgetManager, ids: IntArray) {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse("openramble://dictate"))
                .setClass(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val pending = PendingIntent.getActivity(
                context,
                501,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            // The home screen draws the widget in the device's language. The
            // word and the side the dot sits on are set here, so they follow
            // the language chosen in the app.
            val strings = AppLanguage.localized(context)
            val label = LabelCase.text(strings.getString(R.string.tile_label), AppLanguage.locale(strings))
            val direction = strings.resources.configuration.layoutDirection
            for (widgetId in ids) {
                val views = RemoteViews(context.packageName, R.layout.widget_dictate)
                views.setTextViewText(R.id.widget_label, label)
                views.setInt(R.id.widget_root, "setLayoutDirection", direction)
                views.setOnClickPendingIntent(R.id.widget_root, pending)
                manager.updateAppWidget(widgetId, views)
            }
        }
    }
}
