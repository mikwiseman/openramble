package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import java.io.File
import java.util.UUID
import kotlin.math.roundToLong

/** Joins what was said later onto the dictation it continues. */
object Continuation {
    /**
     * Appends a newly transcribed continuation segment onto an existing [Take],
     * rebasing word timestamps and moment flags onto the merged timeline while
     * preserving the Clean Verbatim layer.
     *
     * With [segmentAudio] the sound of the new part joins the take's own, so the whole take can be
     * played and recognized again. When it cannot be joined nothing changes and the result is
     * `null`: the new part then stays a take of its own.
     *
     * The sound is copied whole, so this is not for the thread that draws, and not for two parts at once.
     * What the person corrects in the take meanwhile is kept.
     */
    fun append(
        store: TakeStore,
        takeId: String,
        segmentText: String,
        segmentWords: List<TimedWord>,
        segmentDurationSec: Double,
        segmentFlags: List<MomentFlag> = emptyList(),
        segmentAudio: File? = null,
        segmentTakeId: String? = null,
    ): Take? {
        val existing = store.take(takeId) ?: return null
        if (segmentTakeId != null && store.take(segmentTakeId) == null) return null
        val cleanSegment = segmentText.trim()
        if (cleanSegment.isEmpty()) return existing

        val before = store.audioFileFor(existing)
        var joined: File? = null
        val baseSec = if (segmentAudio == null) {
            existing.durationSec.coerceAtLeast(0.0)
        } else {
            if (before == null) return null
            // Join under a temporary name so a crash or deletion mid-join leaves no recoverable file.
            val file = store.newTemporaryAudioFile("$takeId-${UUID.randomUUID()}")
            joined = file
            runCatching { WavFile.join(before, segmentAudio, file) }.getOrElse {
                file.delete()
                return null
            }
        }
        val baseMs = (baseSec * 1_000.0).roundToLong()
        val rebasedWords = segmentWords.map { w ->
            w.copy(startSec = w.startSec + baseSec, endSec = w.endSec + baseSec)
        }
        val rebasedFlags = segmentFlags.map { f ->
            f.copy(offsetMs = baseMs + f.offsetMs.coerceAtLeast(0L))
        }

        val updated = store.merge(takeId, consumeId = segmentTakeId, joinedAudio = joined) { current, audioName ->
            val baseText = current.cleanVerbatimText().trim()
            val mergedText = if (baseText.isEmpty()) cleanSegment else "$baseText\n\n$cleanSegment"
            current.copy(
                rambleGroupId = current.rambleGroupId ?: current.id,
                segmentCount = current.segmentCount + 1,
                audioFileName = audioName ?: current.audioFileName,
                durationSec = baseSec + segmentDurationSec.coerceAtLeast(0.0),
                text = mergedText,
                rawVerbatimText = mergedText,
                words = current.words + rebasedWords,
                flags = MomentFlags.sorted(current.flags + rebasedFlags),
                state = TakeState.WRITTEN,
                failure = null,
            )
        }
        if (updated == null) {
            // Deleted while the sound was joined.
            joined?.delete()
        }
        return updated
    }
}
