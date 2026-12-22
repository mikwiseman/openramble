package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.util.Base64
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** What happened, in the words of `core/ramble-sync/src/circle.rs`. */
@Serializable
sealed interface DeviceEvent {
    @Serializable @SerialName("start") data object Start : DeviceEvent
    @Serializable @SerialName("stop") data object Stop : DeviceEvent
    @Serializable @SerialName("adding") data class Adding(val adding: Boolean) : DeviceEvent
    @Serializable @SerialName("add") data class Add(val id: String) : DeviceEvent
    @Serializable @SerialName("compared") data class Compared(val same: Boolean) : DeviceEvent
    @Serializable @SerialName("forget") data class Forget(val id: String) : DeviceEvent
    /** Words that the person sends to be written on the computer [id]. */
    @Serializable @SerialName("write") data class Write(val id: String, val text: String) : DeviceEvent
    @Serializable @SerialName("changed") data object Changed : DeviceEvent
    @Serializable @SerialName("noNetwork") data object NoNetwork : DeviceEvent
    @Serializable @SerialName("found") data class Found(val name: String, val text: Map<String, String>) : DeviceEvent
    @Serializable @SerialName("gone") data class Gone(val name: String) : DeviceEvent
    @Serializable @SerialName("called") data class Called(val call: Long) : DeviceEvent
    @Serializable @SerialName("heard") data class Heard(val call: Long, val frame: String) : DeviceEvent {
        constructor(call: Long, frame: ByteArray) : this(call, Base64.getEncoder().encodeToString(frame))
    }
    @Serializable @SerialName("closed") data class Closed(val call: Long) : DeviceEvent
}

/** A word and a snippet as they travel. */
@Serializable
private data class SharedWord(
    val spoken: String,
    val written: String,
    val inflects: Boolean = true,
    val noAcousticBoost: Boolean = false,
    val allowsPhoneticMatching: Boolean = true,
)

@Serializable
private data class SharedSnippet(val trigger: String, val expansion: String)

@Serializable
private sealed interface DeviceEffect {
    @Serializable @SerialName("open") data class Open(val name: String) : DeviceEffect
    @Serializable @SerialName("close") data object Close : DeviceEffect
    @Serializable @SerialName("announce") data class Announce(val text: Map<String, String>) : DeviceEffect
    @Serializable @SerialName("call") data class Call(val call: Long, val name: String) : DeviceEffect
    @Serializable @SerialName("send") data class Send(val call: Long, val frame: String) : DeviceEffect
    @Serializable @SerialName("wait") data class Wait(val call: Long, val seconds: Long, val longest: Int) : DeviceEffect
    @Serializable @SerialName("hang") data class Hang(val call: Long) : DeviceEffect
    @Serializable @SerialName("cut") data class Cut(val call: Long) : DeviceEffect
    @Serializable @SerialName("save") data object Save : DeviceEffect
    @Serializable @SerialName("write") data class Write(
        val words: List<SharedWord>,
        val snippets: List<SharedSnippet>? = null,
    ) : DeviceEffect
    @Serializable @SerialName("show") data object Show : DeviceEffect
    @Serializable @SerialName("again") data class Again(val seconds: Long) : DeviceEffect
}

/** What the page shows. */
@Serializable
data class DevicesView(
    val devices: List<OtherDevice> = emptyList(),
    val adding: Boolean = false,
    val nearby: List<OtherDevice> = emptyList(),
    val asking: Asking? = null,
    val problem: DevicesTrouble? = null,
    /** The words that were sent last from here. */
    val sent: Sent? = null,
) {
    /** Where a dictation can be written now. Its person may still say no. */
    val computersNear: List<OtherDevice> get() = devices.filter { it.takes }

    /** The person is on the way to a computer that asks. With the screen off, the question would be gone there. */
    val keepsScreenOn: Boolean get() = sent?.fate == Fate.ASKS
}

@Serializable
data class Sent(val id: String, val name: String, val fate: Fate)

/** What became of words that were sent to a computer. */
@Serializable
enum class Fate {
    @SerialName("sending") SENDING,
    @SerialName("asks") ASKS,
    @SerialName("written") WRITTEN,
    @SerialName("waits") WAITS,
    @SerialName("refused") REFUSED,
    @SerialName("busy") BUSY,
    @SerialName("notReached") NOT_REACHED,
    @SerialName("noAnswer") NO_ANSWER,
    @SerialName("old") OLD,
    @SerialName("tooLong") TOO_LONG;

    /** Something can still become of them, and nothing else is sent meanwhile. */
    val isOpen: Boolean get() = this == SENDING || this == ASKS
}

@Serializable
data class OtherDevice(
    val id: String,
    val name: String,
    val kind: String,
    /** When it was last heard, in milliseconds since 1970. */
    val met: Long? = null,
    /** It is near, and can write what is said here. */
    val takes: Boolean = false,
)

@Serializable
data class Asking(
    /** The name of the other device. */
    val name: String,
    val digits: String,
    /** The person said yes here, and the other device has not said it yet. */
    val waits: Boolean,
)

@Serializable
enum class DevicesTrouble {
    @SerialName("noNetwork") NO_NETWORK,
    @SerialName("differed") DIFFERED,
    @SerialName("needsUpdate") NEEDS_UPDATE,
    @SerialName("lost") LOST,
}

/** Connections to other devices. The app's is `system/Nearby.kt`. */
interface Network {
    fun announce(text: Map<String, String>)
    fun call(call: Long, name: String)
    fun send(call: Long, frame: ByteArray)
    /** The next frame of this call may take so many seconds, and have so many bytes. */
    fun wait(call: Long, seconds: Long, longest: Int)
    fun hang(call: Long)
    /** Closes the call now: it is a stranger's, and others need its place. */
    fun cut(call: Long)
    fun close()
}

/**
 * One dictionary and one count of words on all devices of a person.
 *
 * Whom to look for, whom to call and what to share is decided by
 * `ramble_sync::Circle`. This carries it out, on a thread of its own: everything
 * one event comes to is done before the next one is looked at.
 */
class Devices(
    private val file: File,
    private val name: String,
    private val wordBook: WordBook,
    private val stats: RambleStatsStore,
    private val open: (tell: (DeviceEvent) -> Unit) -> Network,
) {
    @Serializable
    private data class Here(
        /** Nothing when the dictionary could not be read. */
        val words: List<SharedWord>?,
        val snippets: List<SharedSnippet>,
        val numbers: RambleStats,
        val now: Long,
    )

    @Serializable
    private data class Answer(
        val effects: List<DeviceEffect>,
        val view: DevicesView,
        val others: RambleStats,
        /** What to keep. Only the core reads it. */
        val book: String? = null,
    )

    private val json = Json {
        classDiscriminator = "t"
        encodeDefaults = true
        ignoreUnknownKeys = true
    }
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private var circle = 0L
    private var network: Network? = null
    private var settling: ScheduledFuture<*>? = null

    private val _view = MutableStateFlow(DevicesView())
    val view: StateFlow<DevicesView> = _view.asStateFlow()

    private val _others = MutableStateFlow(RambleStats())
    /** What the other devices add to the numbers of this one. */
    val others: StateFlow<RambleStats> = _others.asStateFlow()

    fun tell(event: DeviceEvent) {
        worker.execute { answer(event) }
    }

    /** For the network: who calls or says something waits for the answer, so nobody can pile up frames. */
    private fun hear(event: DeviceEvent) {
        val answered = worker.submit { answer(event) }
        if (event is DeviceEvent.Called || event is DeviceEvent.Heard) answered.get()
    }

    /**
     * Something here is different: the dictionary, or one more dictation is
     * counted. The others hear about it once it has settled.
     */
    fun touched() {
        worker.execute {
            settling?.cancel(false)
            settling = null
            // Until it is asked for the first time, nobody knows whether there are others.
            if (circle == 0L || _view.value.devices.isNotEmpty()) sayChanged(SETTLE_SECONDS)
        }
    }

    private fun sayChanged(seconds: Long) {
        val say = {
            settling = null
            answer(DeviceEvent.Changed)
        }
        settling = worker.schedule(say, seconds, TimeUnit.SECONDS)
    }

    private fun answer(event: DeviceEvent) {
        if (circle == 0L) circle = NativeBridge.openDevices(readBook(), name)
        // Nobody else writes in the dictionary between looking at it and
        // joining what the others wrote.
        stats.load()
        val answer = wordBook.exchange { words, snippets, write ->
            val here = Here(
                words = words.map { SharedWord(it.spoken, it.written, it.inflects, it.noAcousticBoost, it.allowsPhoneticMatching) }
                    .takeUnless { wordBook.isUnreadable },
                snippets = snippets.map { SharedSnippet(it.trigger, it.expansion) },
                numbers = stats.stats.value,
                now = System.currentTimeMillis(),
            )
            runCatching {
                checkSaved()
                val said = NativeBridge.tellDevices(circle, json.encodeToString(event), json.encodeToString(here))
                val answer = json.decodeFromString<Answer>(said)
                answer.effects.filterIsInstance<DeviceEffect.Write>().lastOrNull()?.let { joined ->
                    val ids = words.associate { key(it.spoken) to it.id }
                    val snippetIds = snippets.associate { key(it.trigger) to it.id }
                    write(joined.words.map { it.entry(ids) }, joined.snippets.orEmpty().map { it.entry(snippetIds) })
                    checkSaved()
                }
                answer
            }.getOrNull()
        }
        if (answer == null) {
            // Words that could not be written would look like words that were
            // taken out. So this device goes back to what was saved last, and
            // is quiet until the next start.
            startOver()
            return
        }
        answer.book?.let { runCatching { keep(it) } }
        var isCutOff = false
        for (effect in answer.effects) {
            when (effect) {
                is DeviceEffect.Open ->
                    runCatching { network = open(::hear) }.onFailure { isCutOff = true }
                DeviceEffect.Close -> {
                    network?.close()
                    network = null
                }
                is DeviceEffect.Announce -> network?.announce(effect.text)
                is DeviceEffect.Call -> network?.call(effect.call, effect.name)
                is DeviceEffect.Send -> network?.send(effect.call, Base64.getDecoder().decode(effect.frame))
                is DeviceEffect.Wait -> network?.wait(effect.call, effect.seconds, effect.longest)
                is DeviceEffect.Hang -> network?.hang(effect.call)
                is DeviceEffect.Cut -> network?.cut(effect.call)
                is DeviceEffect.Again -> if (settling == null) sayChanged(effect.seconds)
                is DeviceEffect.Write, DeviceEffect.Save, DeviceEffect.Show -> Unit
            }
        }
        _view.value = answer.view
        _others.value = answer.others
        if (isCutOff) answer(DeviceEvent.NoNetwork)
    }

    /**
     * A word that is noted as shared, but is not on the disk, is missing after the next start: it would look
     * taken out, and go from every device.
     */
    private fun checkSaved() = check(!wordBook.unsaved.value) { "the dictionary is not on the disk" }

    private fun startOver() {
        network?.close()
        network = null
        NativeBridge.closeDevices(circle)
        circle = 0L
        val sent = _view.value.sent?.let { if (it.fate.isOpen) it.copy(fate = Fate.NO_ANSWER) else it }
        _view.value = _view.value.copy(adding = false, nearby = emptyList(), asking = null, sent = sent)
    }

    private fun readBook(): String = runCatching { file.readText() }.getOrDefault("")

    /** The file holds keys, and is in the app's own folder, which is not backed up. */
    private fun keep(book: String) {
        file.parentFile?.mkdirs()
        val fresh = File(file.parentFile, "${file.name}.tmp")
        fresh.writeText(book)
        if (!fresh.renameTo(file)) {
            fresh.copyTo(file, overwrite = true)
            fresh.delete()
        }
    }

    private companion object {
        /** A list that is being typed is sent once. */
        const val SETTLE_SECONDS = 3L

        /** What was said, as two devices compare it. */
        fun key(said: String) = said.trim().lowercase()

        /** A word that was here keeps its id. */
        fun SharedWord.entry(ids: Map<String, String>) = DictionaryReplacement(
            id = ids[key(spoken)] ?: UUID.randomUUID().toString(),
            spoken = spoken,
            written = written,
            inflects = inflects,
            noAcousticBoost = noAcousticBoost,
            allowsPhoneticMatching = allowsPhoneticMatching,
        )

        fun SharedSnippet.entry(ids: Map<String, String>) =
            VoiceSnippet(ids[key(trigger)] ?: UUID.randomUUID().toString(), trigger, expansion)
    }
}
