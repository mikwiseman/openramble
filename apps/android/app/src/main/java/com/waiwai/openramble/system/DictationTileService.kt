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
import com.waiwai.openramble.model.ModelPhase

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
        val container = (application as? OpenRambleApp)?.container
        val modelReady = container?.modelSetup?.phase?.value is ModelPhase.Ready
        val recording = container?.dictation?.ui?.value?.isRecording == true
        val strings = AppLanguage.localized(this)
        tile.state = when {
            !modelReady -> Tile.STATE_UNAVAILABLE
            recording -> Tile.STATE_ACTIVE
            else -> Tile.STATE_INACTIVE
        }
        tile.icon = Icon.createWithResource(
            this,
            if (recording) R.drawable.bs_ic_microphone else R.drawable.bs_il_microphone,
        )
        tile.label = strings.getString(R.string.tile_label)
        tile.subtitle = strings.getString(
            if (recording) R.string.first_run_sign_listening else R.string.app_name,
        )
        tile.updateTile()
    }
}
