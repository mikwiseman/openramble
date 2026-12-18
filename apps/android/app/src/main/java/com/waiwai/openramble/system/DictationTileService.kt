package com.waiwai.openramble.system

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R

class DictationTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        updateTile()
    }

    override fun onClick() {
        super.onClick()
        val dictation = (application as? OpenRambleApp)?.container?.dictation
        if (dictation != null && dictation.ui.value.isRecording) {
            dictation.stopFromExternal()
            updateTile()
            return
        }
        val intent = MainActivity.startDictationIntent(this)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                401,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        val recording = (application as? OpenRambleApp)?.container?.dictation?.ui?.value?.isRecording == true
        tile.state = if (recording) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(
            this,
            if (recording) R.drawable.bs_ic_microphone else R.drawable.bs_il_microphone,
        )
        tile.label = AppLanguage.localized(this)
            .getString(if (recording) R.string.action_stop else R.string.tile_label)
        tile.updateTile()
    }
}
