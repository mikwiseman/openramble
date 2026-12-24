package com.waiwai.openramble.system

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R

/**
 * Android ends the app when a foreground service is stopped before it has shown its notification,
 * as a quick second tap would do. Such a service shows it first and then stops itself.
 *
 * Every start has a number. Android still hands over a start that was waiting when its service was
 * stopped, and that says nothing about the service that was started since.
 */
internal class ServiceState {
    private var wanted = false
    private var shown = false
    private var last = 0
    private var ended = 0

    /** The number of this start. */
    @Synchronized
    fun start(): Int {
        wanted = true
        return ++last
    }

    /** Whether the service can be stopped now. */
    @Synchronized
    fun stop(): Boolean {
        wanted = false
        return shown.also { if (it) end() }
    }

    /** Android has handed over [start], and the notification is there or was refused. Whether the service stops itself. */
    @Synchronized
    fun begun(start: Int, isShown: Boolean = true): Boolean {
        if (start <= ended) return false
        shown = wanted && isShown
        if (!shown) end()
        return !shown
    }

    /** The service goes, with every start it was given until now. */
    private fun end() {
        shown = false
        ended = last
    }
}

/**
 * Holds a microphone foreground notification while OpenRamble is listening, so
 * recording continues reliably when switching apps or locking the phone.
 */
class RecordingService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
    }

    override fun onDestroy() {
        running = null
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                (application as? OpenRambleApp)?.container?.dictation?.stopAndTranscribe()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START -> {
                val strings = AppLanguage.localized(this)
                ensureChannel(strings)
                val notification = buildNotification(strings)
                val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                } else {
                    0
                }
                val isShown = runCatching { ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type) }.isSuccess
                if (state.begun(intent.getIntExtra(EXTRA_START, 0), isShown)) stopSelf()
                if (!isShown) (application as? OpenRambleApp)?.container?.dictation?.onNotificationRefused()
            }
        }
        return START_NOT_STICKY
    }

    /** Made again on every start: that is how the channel's name follows the app's language. */
    private fun ensureChannel(strings: Context) {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            strings.getString(R.string.notification_channel_recording),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun buildNotification(strings: Context, paused: Boolean = false): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val stopIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, RecordingService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val voiceLockOn = (application as? OpenRambleApp)?.container?.let { container ->
            container.settings.state.value.voiceLockEnabled &&
                container.dictation.voiceLockModelReady &&
                container.dictation.voiceLock.knowsVoice
        } == true
        val contentText = strings.getString(
            if (voiceLockOn) {
                R.string.notification_recording_text_voice_lock
            } else {
                R.string.notification_recording_text
            },
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_openramble)
            .setContentTitle(strings.getString(if (paused) R.string.state_paused else R.string.notification_recording_title))
            .setContentText(contentText)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openIntent)
            .addAction(0, strings.getString(R.string.action_stop), stopIntent)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "openramble_recording"
        const val NOTIFICATION_ID = 4201
        const val ACTION_START = "com.waiwai.openramble.action.START_RECORDING_SERVICE"
        const val ACTION_STOP = "com.waiwai.openramble.action.STOP_RECORDING_SERVICE"

        private const val EXTRA_START = "start"

        /** False when Android does not let the service start. */
        fun start(context: Context): Boolean {
            val start = state.start()
            return runCatching {
                val intent = Intent(context, RecordingService::class.java)
                intent.action = ACTION_START
                intent.putExtra(EXTRA_START, start)
                context.startForegroundService(intent)
            }.isSuccess
        }

        fun stop(context: Context) {
            if (state.stop()) runCatching { context.stopService(Intent(context, RecordingService::class.java)) }
        }

        /** Says in the notification that the recording waits, or that it goes on. The service itself stays. */
        fun show(paused: Boolean) {
            val service = running ?: return
            val notification = service.buildNotification(AppLanguage.localized(service), paused)
            runCatching { service.getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification) }
        }

        private var running: RecordingService? = null
        private val state = ServiceState()
    }
}
