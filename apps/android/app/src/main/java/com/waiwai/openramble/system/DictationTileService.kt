package com.waiwai.openramble.system

import android.app.PendingIntent
import android.graphics.drawable.Icon
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.core.service.quicksettings.PendingIntentActivityWrapper
import androidx.core.service.quicksettings.TileServiceCompat
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

class DictationTileService : TileService() {
    private var watching: Job? = null

    /** As long as the tile can be seen it says what the microphone does, also when the recording ends by itself. */
    override fun onStartListening() {
        super.onStartListening()
        val container = (application as? OpenRambleApp)?.container ?: return
        watching?.cancel()
        watching = container.scope.launch {
            container.dictation.ui.map { it.isRecording }.distinctUntilChanged().collect { updateTile() }
        }
    }

    override fun onStopListening() {
        watching?.cancel()
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        val dictation = (application as? OpenRambleApp)?.container?.dictation
        if (dictation != null && dictation.ui.value.isRecording) {
            dictation.stopAndTranscribe()
            updateTile()
            return
        }
        val activity = PendingIntentActivityWrapper(
            this,
            401,
            MainActivity.startDictationIntent(this),
            PendingIntent.FLAG_UPDATE_CURRENT,
            false, // immutable
        )
        TileServiceCompat.startActivityAndCollapse(this, activity)
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        val container = (application as? OpenRambleApp)?.container
        val recording = container?.dictation?.ui?.value?.isRecording == true
        val strings = AppLanguage.localized(this)
        // Without the speech model a tap opens the app, where it is downloaded.
        tile.state = if (recording) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(
            this,
            if (recording) R.drawable.bs_sg_stop else R.drawable.bs_il_record,
        )
        tile.label = strings.getString(R.string.tile_label)
        tile.subtitle = strings.getString(
            if (recording) R.string.first_run_sign_listening else R.string.app_name,
        )
        tile.updateTile()
    }
}
