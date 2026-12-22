package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.util.Base64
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
    @Serializable @SerialName("wait") data class Wait(val call: Long, val seconds: Long) : DeviceEffect
    @Serializable @SerialName("hang") data class Hang(val call: Long) : DeviceEffect
    @Serializable @SerialName("save") data object Save : DeviceEffect
    @Serializable @SerialName("write") data class Write(
        val words: List<SharedWord>,
        val snippets: List<SharedSnippet>? = null,
    ) : DeviceEffect
    @Serializable @SerialName("show") data object Show : DeviceEffect
}

/** What the page shows. */
@Serializable
data class DevicesView(
    val devices: List<OtherDevice> = emptyList(),
    val adding: Boolean = false,
    val nearby: List<OtherDevice> = emptyList(),
    val asking: Asking? = null,
    val problem: DevicesTrouble? = null,
)

@Serializable
data class OtherDevice(
    val id: String,
    val name: String,
    val kind: String,
    /** When it was last heard, in milliseconds since 1970. */
    val met: Long? = null,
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
    fun wait(call: Long, seconds: Long)
    fun hang(call: Long)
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
        val book: JsonObject? = null,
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
    /** The numbers of all other devices together. */
    val others: StateFlow<RambleStats> = _others.asStateFlow()

    fun tell(event: DeviceEvent) {
        worker.execute { answer(event) }
    }

    /**
     * Something here is different: the dictionary, or one more dictation is
     * counted. The others hear about it once it has settled.
     */
    fun touched() {
        worker.execute {
            settling?.cancel(false)
            if (_view.value.devices.isNotEmpty()) {
                settling = worker.schedule({ answer(DeviceEvent.Changed) }, SETTLE_SECONDS, TimeUnit.SECONDS)
            }
        }
    }

    private fun answer(event: DeviceEvent) {
        if (circle == 0L) circle = NativeBridge.openDevices(readBook(), name)
        // Nobody else writes in the dictionary between looking at it and
        // joining what the others wrote.
        val answer = wordBook.exchange { words, snippets, write ->
            val here = Here(
                words = words.map { SharedWord(it.spoken, it.written, it.inflects, it.noAcousticBoost, it.allowsPhoneticMatching) }
                    .takeUnless { wordBook.isUnreadable },
                snippets = snippets.map { SharedSnippet(it.trigger, it.expansion) },
                numbers = stats.stats.value,
                now = System.currentTimeMillis(),
            )
            val said = NativeBridge.tellDevices(circle, json.encodeToString(event), json.encodeToString(here))
            val answer = json.decodeFromString<Answer>(said)
            val joined = answer.effects.filterIsInstance<DeviceEffect.Write>().lastOrNull()
            val written = joined == null || runCatching {
                write(joined.words.map { it.entry(words) }, joined.snippets.orEmpty().map { it.entry(snippets) })
            }.isSuccess
            answer.takeIf { written }
        }
        if (answer == null) {
            // Words that could not be written would look like words that were
            // taken out. So this device goes back to what was saved last, and
            // is quiet until the next start.
            startOver()
            return
        }
        answer.book?.let { runCatching { keep(it.toString()) } }
        var isCutOff = false
        for (effect in answer.effects) {
            when (effect) {
                is DeviceEffect.Open ->
                    runCatching { network = open(::tell) }.onFailure { isCutOff = true }
                DeviceEffect.Close -> {
                    network?.close()
                    network = null
                }
                is DeviceEffect.Announce -> network?.announce(effect.text)
                is DeviceEffect.Call -> network?.call(effect.call, effect.name)
                is DeviceEffect.Send -> network?.send(effect.call, Base64.getDecoder().decode(effect.frame))
                is DeviceEffect.Wait -> network?.wait(effect.call, effect.seconds)
                is DeviceEffect.Hang -> network?.hang(effect.call)
                is DeviceEffect.Write, DeviceEffect.Save, DeviceEffect.Show -> Unit
            }
        }
        _view.value = answer.view
        _others.value = answer.others
        if (isCutOff) answer(DeviceEvent.NoNetwork)
    }

    private fun startOver() {
        network?.close()
        network = null
        NativeBridge.closeDevices(circle)
        circle = 0L
        _view.value = _view.value.copy(adding = false, nearby = emptyList(), asking = null)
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

        fun same(one: String, other: String) = one.trim().lowercase() == other.trim().lowercase()

        /** A word that was here keeps its id. */
        fun SharedWord.entry(here: List<DictionaryReplacement>): DictionaryReplacement {
            val known = here.find { same(it.spoken, spoken) } ?: DictionaryReplacement(spoken = spoken, written = written)
            return known.copy(
                spoken = spoken,
                written = written,
                inflects = inflects,
                noAcousticBoost = noAcousticBoost,
                allowsPhoneticMatching = allowsPhoneticMatching,
            )
        }

        fun SharedSnippet.entry(here: List<VoiceSnippet>): VoiceSnippet =
            (here.find { same(it.trigger, trigger) } ?: VoiceSnippet(trigger = trigger, expansion = expansion))
                .copy(trigger = trigger, expansion = expansion)
    }
}
