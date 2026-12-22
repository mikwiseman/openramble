package com.waiwai.openramble.system

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.DownloadKeeper
import com.waiwai.openramble.model.ModelPhase
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch

/** What the notification says of a download: how much of it is there, or null while it is being checked. */
internal data class DownloadLine(val percent: Int?) {
    companion object {
        fun of(phase: ModelPhase): DownloadLine = DownloadLine(
            (phase as? ModelPhase.Downloading)?.takeIf { it.total > 0L }
                ?.let { (it.received * 100L / it.total).toInt().coerceIn(0, 100) },
        )
    }
}

/**
 * Lets the download of the speech model go on when the person leaves the app, and has it taken up again when
 * the network is back or Android ended the app. It asks no server for anything: ModelDownload.kt does.
 *
 * From Android 14 on it is a transfer the person started, which may take as long as it needs. Before that it
 * is an ordinary job, which Android may stop after ten minutes and start again a little later.
 */
class ModelDownloadJob : JobService() {
    private val scope = MainScope()
    private var watch: Job? = null

    override fun onStartJob(params: JobParameters): Boolean {
        running = true
        val container = (application as OpenRambleApp).container
        val setup = container.modelSetup
        val strings = AppLanguage.localized(this)
        makeChannel(strings)
        show(params, strings, DownloadLine(null), R.string.settings_section_model)
        watch = scope.launch {
            container.dictation.opening?.join()
            setup.resumeDownload()
            val last = setup.underWay
                .map { phase -> phase to phase?.let(DownloadLine::of) }
                .distinctUntilChanged { a, b -> a.second == b.second && waits(a.first) == waits(b.first) }
                .onEach { (_, line) -> if (line != null) show(params, strings, line, R.string.setup_checking) }
                .first { (phase, _) -> phase == null || waits(phase) }
            leave()
            jobFinished(params, waits(last.first))
        }
        return true
    }

    /** The network went away, or the time is over. */
    override fun onStopJob(params: JobParameters): Boolean {
        watch?.cancel()
        leave()
        return true
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun waits(phase: ModelPhase?) = (phase as? ModelPhase.Downloading)?.waiting == true

    private fun leave() {
        running = false
        getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
    }

    private fun makeChannel(strings: Context) {
        val channel = NotificationChannel(
            CHANNEL_ID,
            strings.getString(R.string.settings_section_model),
            NotificationManager.IMPORTANCE_LOW,
        )
        channel.setShowBadge(false)
        getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
    }

    private fun show(params: JobParameters, strings: Context, line: DownloadLine, withoutPercent: Int) {
        val open = PendingIntent.getActivity(
            this,
            3,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_openramble)
            .setContentTitle(
                line.percent?.let { strings.getString(R.string.first_run_downloading_pct, it) }
                    ?: strings.getString(withoutPercent),
            )
            .setProgress(100, line.percent ?: 0, line.percent == null)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(open)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            setNotification(params, NOTIFICATION_ID, notification, JOB_END_NOTIFICATION_POLICY_REMOVE)
        } else {
            getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification)
        }
    }

    /** Asks Android for the job when a download begins, and gives it back when there is nothing left to do. */
    class Keeper(private val context: Context) : DownloadKeeper {
        private val jobs: JobScheduler? get() = context.getSystemService(JobScheduler::class.java)

        override fun begin(bytes: Long): Boolean {
            // Asking again would stop the job that is taking this very download up.
            if (running) return true
            val job = JobInfo.Builder(JOB_ID, ComponentName(context, ModelDownloadJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setBackoffCriteria(TRY_AGAIN_AFTER_MS, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                job.setUserInitiated(true)
                    .setEstimatedNetworkBytes(bytes, JobInfo.NETWORK_BYTES_UNKNOWN.toLong())
            }
            // Without the job the download goes on for as long as the app is open.
            return runCatching { jobs?.schedule(job.build()) == JobScheduler.RESULT_SUCCESS }.getOrDefault(false)
        }

        override fun end() {
            runCatching { jobs?.cancel(JOB_ID) }
        }
    }

    private companion object {
        const val CHANNEL_ID = "openramble_model"
        const val NOTIFICATION_ID = 4202
        const val JOB_ID = 1
        const val TRY_AGAIN_AFTER_MS = 10_000L

        /** Android has started the job. Read and written on the main thread. */
        var running = false
    }
}
