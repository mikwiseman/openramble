package com.waiwai.openramble

import com.waiwai.openramble.model.DeviceEvent
import com.waiwai.openramble.model.Devices
import com.waiwai.openramble.model.DevicesTrouble
import com.waiwai.openramble.model.RambleStats
import com.waiwai.openramble.model.RambleStatsStore
import com.waiwai.openramble.model.WordBook
import com.waiwai.openramble.system.Nearby
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.time.LocalDate
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Two phones on one computer: the real protocol from the native library, the
 * real sockets, and a Bonjour that only carries what is said across the room.
 */
class DevicesTest {
    @get:Rule
    val tmp = TemporaryFolder()

    /** Everyone who is on the air. */
    private class Room {
        private class One(val lines: Nearby.Lines, var port: Int = 0, var text: Map<String, String>? = null)

        private val all = mutableListOf<One>()

        /** Where the one who is on the air answers. */
        val port get() = synchronized(all) { all.single().port }

        fun bonjour(lines: Nearby.Lines): Nearby.Bonjour {
            val me = One(lines)
            synchronized(all) {
                all.forEach { other -> other.text?.let { hear(me, other) } }
                all += me
            }
            return object : Nearby.Bonjour {
                override fun announce(port: Int, text: Map<String, String>) = synchronized(all) {
                    me.port = port
                    me.text = text
                    all.filter { it !== me }.forEach { hear(it, me) }
                }

                override fun close() = synchronized(all) {
                    all -= me
                    all.forEach { other -> me.text?.let { other.lines.gone(it.getValue("i")) } }
                }
            }
        }

        private fun hear(who: One, said: One) {
            val text = said.text ?: return
            val address = InetSocketAddress(InetAddress.getLoopbackAddress(), said.port)
            who.lines.found(text.getValue("i"), listOf(address), text)
        }
    }

    private inner class Phone(name: String, room: Room, val folder: File = tmp.newFolder(name)) {
        val words = WordBook(File(folder, "words.json"))
        val stats = RambleStatsStore(File(folder, "stats.json"))
        val devices = Devices(File(folder, "devices.json"), name, words, stats) { tell -> Nearby(room::bonjour, tell, door()) }

        val view get() = devices.view.value
        fun written() = words.entries.value.map { it.written }.sorted()
        fun totalWords() = (stats.stats.value + devices.others.value).totalWords
    }

    /**
     * On 127.0.0.1 alone. A door on all addresses can get a port that another
     * program of this computer has there, and then that program answers.
     */
    private fun door() = ServerSocket(0, 50, InetAddress.getLoopbackAddress())

    @Before
    fun loadsTheLibraryOfThisComputer() {
        val library = File("../native/target/debug").listFiles { file -> file.name in LIBRARIES }.orEmpty().firstOrNull()
        assumeTrue("cargo build in apps/android/native first", library != null)
        System.load(library!!.absolutePath)
        // The app loads it by name, which only a phone can.
        Class.forName("com.waiwai.openramble.engine.NativeBridge").getDeclaredField("loaded").apply {
            isAccessible = true
            setBoolean(null, true)
        }
    }

    private fun until(what: String, isSo: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000
        while (!isSo()) {
            assertTrue("never: $what", System.nanoTime() < end)
            Thread.sleep(10)
        }
    }

    private fun compare(one: Phone, other: Phone) {
        one.devices.tell(DeviceEvent.Adding(true))
        other.devices.tell(DeviceEvent.Adding(true))
        until("the other one is listed") { one.view.nearby.isNotEmpty() }
        one.devices.tell(DeviceEvent.Add(one.view.nearby.single().id))
        until("both show digits") { one.view.asking != null && other.view.asking != null }
        assertEquals(one.view.asking!!.digits, other.view.asking!!.digits)
    }

    @Test
    fun twoPhonesShareWordsSnippetsAndNumbers() {
        val room = Room()
        val (one, other) = Phone("one", room) to Phone("other", room)
        one.words.add(spoken = "kuber neties", written = "Kubernetes")
        one.words.addSnippet("my site", "https://waiwai.is/ramble")
        one.stats.recordTake(words = 100, speakingSeconds = 40.0)
        other.words.add(spoken = "vai vai", written = "WaiWai")
        other.stats.recordTake(words = 20, speakingSeconds = 8.0)
        val kept = one.words.entries.value.single()

        compare(one, other)
        assertEquals("nothing is shared before both agree", listOf("WaiWai"), other.written())
        one.devices.tell(DeviceEvent.Compared(true))
        other.devices.tell(DeviceEvent.Compared(true))
        val both = listOf("Kubernetes", "WaiWai")
        until("one dictionary") { one.written() == both && other.written() == both }
        until("nobody waits") { listOf(one, other).all { it.view.devices.size == 1 && it.view.asking == null && !it.view.adding } }
        assertTrue("a word keeps its id", kept in one.words.entries.value)
        assertEquals("https://waiwai.is/ramble", other.words.snippets.value.single().expansion)
        until("one count") { one.totalWords() == 120L && other.totalWords() == 120L }
        assertNull(one.view.problem)

        // One leaves the screen and comes back. Meanwhile the other one changed.
        one.devices.tell(DeviceEvent.Stop)
        other.words.removeWord(other.words.entries.value.first { it.written == "Kubernetes" }.id)
        one.devices.tell(DeviceEvent.Start)
        until("the word is gone here too") { one.written() == listOf("WaiWai") }

        // Forgotten, the other one is not answered, and the words stay.
        one.devices.tell(DeviceEvent.Forget(one.view.devices.single().id))
        until("it is forgotten") { one.view.devices.isEmpty() }
        assertEquals(listOf("WaiWai"), one.written())
        assertEquals(120L, one.totalWords())
    }

    /** A word that is not on the disk is missing after the next start, which is not the same as taken out. */
    @Test
    fun aFullDiskTakesNoWordFromTheOtherDevice() {
        val room = Room()
        val (one, other) = Phone("one", room) to Phone("other", room)
        compare(one, other)
        listOf(one, other).forEach { it.devices.tell(DeviceEvent.Compared(true)) }
        until("both are added") { listOf(one, other).all { it.view.devices.size == 1 && it.view.asking == null } }
        one.devices.tell(DeviceEvent.Stop)

        val full = File(one.folder, "words.json.tmp").also { File(it, "in the way").mkdirs() }
        other.words.add(spoken = "anna", written = "Anna")
        one.devices.tell(DeviceEvent.Start)
        until("there is no room for it") { one.words.unsaved.value }
        // Its own words are not shared either.
        one.words.add(spoken = "sea i", written = "CI")
        one.devices.tell(DeviceEvent.Start)
        Thread.sleep(300)
        assertEquals(listOf("Anna"), other.written())

        // Android ends the app, and there is room when it starts again.
        one.devices.tell(DeviceEvent.Stop)
        Thread.sleep(100)
        full.deleteRecursively()
        val again = Phone("one", room, one.folder)
        assertEquals(emptyList<String>(), again.written())
        again.devices.tell(DeviceEvent.Start)
        until("it comes again") { again.written() == listOf("Anna") }
        assertEquals(listOf("Anna"), other.written())
    }

    @Test
    fun wordsThatFoundNoRoomAreSharedOnceThereIsSome() {
        val room = Room()
        val (one, other) = Phone("one", room) to Phone("other", room)
        compare(one, other)
        listOf(one, other).forEach { it.devices.tell(DeviceEvent.Compared(true)) }
        until("both are added") { listOf(one, other).all { it.view.devices.size == 1 && it.view.asking == null } }
        val full = File(one.folder, "words.json.tmp").also { File(it, "in the way").mkdirs() }
        one.words.add(spoken = "anna", written = "Anna")
        one.devices.tell(DeviceEvent.Changed)
        Thread.sleep(300)
        assertTrue(other.written().isEmpty())
        full.deleteRecursively()
        one.devices.tell(DeviceEvent.Start)
        until("it is there too") { other.written() == listOf("Anna") }
        assertFalse(one.words.unsaved.value)
        assertEquals(listOf("Anna"), WordBook(File(one.folder, "words.json")).entries.value.map { it.written })
    }

    @Test
    fun digitsThatDifferShareNothingAndBothSaySo() {
        val room = Room()
        val (one, other) = Phone("one", room) to Phone("other", room)
        one.words.add(spoken = "anna", written = "Anna")
        compare(one, other)
        other.devices.tell(DeviceEvent.Compared(false))
        until("both say why") { listOf(one, other).all { it.view.problem == DevicesTrouble.DIFFERED && it.view.asking == null } }
        assertTrue(other.written().isEmpty() && other.view.devices.isEmpty())
    }

    /** They hold the line and say nothing, or something else. */
    @Test
    fun strangersWhoCrowdTheDoorDoNotKeepAKnownDeviceOut() {
        val room = Room()
        val (one, other) = Phone("one", room) to Phone("other", room)
        compare(one, other)
        listOf(one, other).forEach { it.devices.tell(DeviceEvent.Compared(true)) }
        until("both are added") { listOf(one, other).all { it.view.devices.size == 1 && it.view.asking == null } }
        one.devices.tell(DeviceEvent.Stop)
        one.words.add(spoken = "anna", written = "Anna")
        Thread.sleep(500)
        val crowd = List(40) { nth ->
            Socket(InetAddress.getLoopbackAddress(), room.port).also {
                if (nth % 2 == 0) runCatching { it.getOutputStream().write(Nearby.framed("hello".toByteArray())) }
            }
        }
        one.devices.tell(DeviceEvent.Start)
        until("it gets in") { other.written() == listOf("Anna") }
        crowd.forEach { it.close() }
    }

    @Test
    fun onlyAnAddressAtHomeIsCalled() {
        for (near in listOf("192.168.1.7", "10.0.0.3", "172.16.4.4", "169.254.1.1", "127.0.0.1")) {
            assertTrue(near, Nearby.isLocal(InetAddress.getByName(near)))
        }
        for (far in listOf("8.8.8.8", "172.32.0.1", "100.64.0.1", "0.0.0.0", "2001:4860:4860::8888")) {
            assertFalse(far, Nearby.isLocal(InetAddress.getByName(far)))
        }
    }

    @Test
    fun aFrameComesBackAsItWasAndALongOneIsRefused() {
        fun read(bytes: ByteArray) = Nearby.readFrame(DataInputStream(ByteArrayInputStream(bytes)), longest = 5)
        val framed = Nearby.framed("hello".toByteArray())
        assertEquals("hello", read(framed).toString(Charsets.UTF_8))
        for (wrong in listOf(framed.copyOf(7), Nearby.framed("longer".toByteArray()), byteArrayOf(-1, 0, 0, 0))) {
            assertNotNull(runCatching { read(wrong) }.exceptionOrNull() as? IOException)
        }
    }

    /** A call listens from the first moment, and how long the answer may be is said a little later. */
    @Test
    fun anAnswerIsHeardAlsoWhenItsLengthIsAllowedAfterTheCallBegan() {
        val events = LinkedBlockingQueue<DeviceEvent>()
        var lines: Nearby.Lines? = null
        val nearby = Nearby({
            lines = it
            object : Nearby.Bonjour {
                override fun announce(port: Int, text: Map<String, String>) = Unit
                override fun close() = Unit
            }
        }, events::put, door())
        try {
            door().use { otherDoor ->
                otherDoor.soTimeout = 5_000
                val address = InetSocketAddress(otherDoor.inetAddress, otherDoor.localPort)
                lines!!.found("other", listOf(address), mapOf("i" to "other"))
                assertTrue(events.poll(5, TimeUnit.SECONDS) is DeviceEvent.Found)
                nearby.call(-1, "other")
                otherDoor.accept().use { other ->
                    // Long enough for the call to listen already.
                    Thread.sleep(200)
                    nearby.wait(-1, seconds = 5, longest = 5)
                    other.getOutputStream().write(Nearby.framed("hello".toByteArray()))
                    assertEquals(DeviceEvent.Heard(-1, "hello".toByteArray()), events.poll(5, TimeUnit.SECONDS))
                }
            }
        } finally {
            nearby.close()
        }
    }

    /** Somebody on the same network who opens many connections and never stops talking. */
    @Test
    fun aStrangerWhoNeverStopsTalkingIsNotHeardForLong() {
        val heard = AtomicInteger()
        var nearby: Nearby? = null
        val silent = object : Nearby.Bonjour {
            override fun announce(port: Int, text: Map<String, String>) = Unit
            override fun close() = Unit
        }
        nearby = Nearby({ silent }, tell = { event ->
            when (event) {
                is DeviceEvent.Called -> nearby!!.wait(event.call, seconds = 5, longest = 2_048)
                is DeviceEvent.Heard -> {
                    heard.incrementAndGet()
                    nearby!!.hang(event.call)
                }
                else -> Unit
            }
        }, door())
        try {
            Socket(InetAddress.getLoopbackAddress(), nearby.port).use { stranger ->
                stranger.soTimeout = 5_000
                val to = stranger.getOutputStream()
                to.write(Nearby.framed(ByteArray(8)))
                assertEquals("the end of what the phone says", -1, stranger.getInputStream().read())
                val before = heard.get()
                val talks = runCatching { repeat(200_000) { to.write(Nearby.framed(ByteArray(8))) } }
                assertTrue("the phone has closed the door", talks.isFailure)
                assertTrue("${heard.get() - before}", heard.get() - before <= 1)
            }
        } finally {
            nearby.close()
        }
    }

    @Test
    fun twoDevicesCountTheSameDayOnce() {
        val today = LocalDate.of(2026, 12, 22)
        val one = RambleStats().with(words = 100, speakingSeconds = 40.0, day = 20261222).with(10, 4.0, 20261221)
        val other = RambleStats().with(words = 20, speakingSeconds = 8.0, day = 20261222)
        val both = (one + other).numbers(today)
        assertEquals(130L, both.words)
        assertEquals(listOf(10L, 120L), both.days.takeLast(2))
        assertEquals(one, one + RambleStats())
    }

    private companion object {
        val LIBRARIES = listOf("libopenramble_android.so", "libopenramble_android.dylib")
    }
}
