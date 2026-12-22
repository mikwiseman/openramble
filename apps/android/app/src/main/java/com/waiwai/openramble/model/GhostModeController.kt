package com.waiwai.openramble.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Ghost Mode policy and ephemeral session buffer (#23). Dictations stay in memory. The sound of an
 * opened file is in a temporary file until its sheet is closed, or until the next start of the app.
 * Mirrors `core/ramble-core/src/ghost.rs`: when active, no dictation is written
 * to TakeStore, Markdown Vault, Recall index, recovery drafts, and numeric Stats.
 */
data class GhostModeConfig(
    val enabled: Boolean = false,
    val ephemeralClipboard: Boolean = false,
)

data class PersistencePreferences(
    val saveHistory: Boolean = true,
    val saveAudio: Boolean = true,
    val exportMarkdownVault: Boolean = false,
    val indexForRecall: Boolean = true,
    val recordNumericStats: Boolean = true,
    val saveRecoveryDraft: Boolean = true,
)

data class PersistenceDecision(
    val writeHistory: Boolean,
    val writeAudioFile: Boolean,
    val writeMarkdownVault: Boolean,
    val indexForRecall: Boolean,
    val updateWordStats: Boolean,
    val retainDraftOnDisk: Boolean,
    val ephemeralClipboardOnly: Boolean,
    val maxDiskBytes: Long?,
) {
    val isZeroTrace: Boolean
        get() = !writeHistory &&
            !writeAudioFile &&
            !writeMarkdownVault &&
            !indexForRecall &&
            !updateWordStats &&
            !retainDraftOnDisk &&
            maxDiskBytes == 0L

    fun allowsDiskWrite(byteCount: Long): Boolean =
        maxDiskBytes?.let { byteCount <= it } ?: true
}

/**
 * RAM-only audio and transcript buffer that zeroes all backing arrays on wipe.
 */
class GhostSessionBuffer {
    private var audio = FloatArray(0)
    private var audioLen = 0
    private var transcriptChars = CharArray(0)
    private var wiped = false

    val audioSize: Int
        @Synchronized get() = audioLen

    val isWiped: Boolean
        @Synchronized get() = wiped

    @Synchronized
    fun appendAudio(samples: FloatArray) {
        if (samples.isEmpty()) return
        wiped = false
        val needed = audioLen + samples.size
        if (needed > audio.size) {
            val grown = FloatArray(maxOf(needed, audio.size * 2, 16_000))
            System.arraycopy(audio, 0, grown, 0, audioLen)
            audio.fill(0f)
            audio = grown
        }
        System.arraycopy(samples, 0, audio, audioLen, samples.size)
        audioLen = needed
    }

    @Synchronized
    fun snapshotAudio(): FloatArray = audio.copyOf(audioLen)

    @Synchronized
    fun setTranscript(text: String) {
        transcriptChars.fill('\u0000')
        transcriptChars = text.toCharArray()
        wiped = false
    }

    @Synchronized
    fun transcript(): String = String(transcriptChars)

    @Synchronized
    fun wipe() {
        audio.fill(0f)
        audio = FloatArray(0)
        audioLen = 0
        transcriptChars.fill('\u0000')
        transcriptChars = CharArray(0)
        wiped = true
    }
}

/** [onChanged] keeps the switch, so that it is still on after Android has ended the app. */
class GhostModeController(
    initialEnabled: Boolean = false,
    private val onChanged: (Boolean) -> Unit = {},
) {
    private val _isActive = MutableStateFlow(initialEnabled)
    val isActive: StateFlow<Boolean> = _isActive.asStateFlow()

    val buffer = GhostSessionBuffer()

    fun setActive(enabled: Boolean) {
        if (!enabled) {
            buffer.wipe()
        }
        _isActive.value = enabled
        onChanged(enabled)
    }

    fun toggle(): Boolean {
        val next = !_isActive.value
        setActive(next)
        return next
    }

    fun evaluate(prefs: PersistencePreferences = PersistencePreferences()): PersistenceDecision {
        return if (_isActive.value) {
            PersistenceDecision(
                writeHistory = false,
                writeAudioFile = false,
                writeMarkdownVault = false,
                indexForRecall = false,
                updateWordStats = false,
                retainDraftOnDisk = false,
                ephemeralClipboardOnly = true,
                maxDiskBytes = 0L,
            )
        } else {
            PersistenceDecision(
                writeHistory = prefs.saveHistory,
                writeAudioFile = prefs.saveHistory && prefs.saveAudio,
                writeMarkdownVault = prefs.exportMarkdownVault,
                indexForRecall = prefs.indexForRecall,
                updateWordStats = prefs.recordNumericStats,
                retainDraftOnDisk = prefs.saveRecoveryDraft,
                ephemeralClipboardOnly = false,
                maxDiskBytes = null,
            )
        }
    }
}
