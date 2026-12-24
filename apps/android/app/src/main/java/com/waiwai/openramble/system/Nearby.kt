package com.waiwai.openramble.system

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import androidx.annotation.RequiresApi
import com.waiwai.openramble.model.DeviceEvent
import com.waiwai.openramble.model.Network
import java.io.DataInputStream
import java.io.IOException
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * The other devices of this person, on the same network and nowhere else.
 *
 * The second and last file of this app that opens a connection, and
 * `scripts/check-network-surface.sh` knows it by name. It says over Bonjour
 * that Ramble is here, finds the others, and carries frames between two
 * devices. What the frames say, who is known and what is shared is decided by
 * `core/ramble-sync`, which has no network access of its own.
 *
 * Three things hold here. Nothing is opened before the person adds a first
 * device. Only addresses of the local network are called or answered. And no
 * frame is ever written in a log.
 */
class Nearby(
    bonjour: (Lines) -> Bonjour,
    private val tell: (DeviceEvent) -> Unit,
    /** Where the others come in. A test puts its own in, on 127.0.0.1 alone. */
    private val door: ServerSocket = ServerSocket(0),
) : Network {
    /** Finds the others. A test puts its own in, because Bonjour needs a phone. */
    interface Bonjour {
        fun announce(port: Int, text: Map<String, String>)
        fun close()
    }

    /** What Bonjour found, for [Nearby]. */
    interface Lines {
        fun found(name: String, addresses: List<InetSocketAddress>, text: Map<String, String>)
        fun gone(name: String)
        fun failed()
    }

    private sealed interface Order {
        class Send(val frame: ByteArray) : Order
        /** The next order or frame may take this long. */
        class Wait(val seconds: Long) : Order
        /** Close the call once everything is sent. */
        data object Hang : Order
        /** Close it now: others need its place. */
        data object Cut : Order
    }

    /** One call, as long as it goes on. */
    private class Line {
        val orders = LinkedBlockingQueue<Order>()
        /** The most bytes the next frame may have. [wait] says so. */
        @Volatile var longest = 0
        /** The last word is said, and nothing is heard any more. */
        @Volatile var isOver = false
    }

    private val calls = ConcurrentHashMap<Long, Line>()
    private val sockets = ConcurrentHashMap.newKeySet<Socket>()
    private val addresses = ConcurrentHashMap<String, List<InetSocketAddress>>()
    private val said = ConcurrentHashMap<String, Map<String, String>>()
    private val visitors = AtomicInteger()

    val port: Int get() = door.localPort

    private val bonjour = bonjour(object : Lines {
        override fun found(name: String, addresses: List<InetSocketAddress>, text: Map<String, String>) {
            this@Nearby.addresses[name] = addresses.filter { isLocal(it.address) }
            // Android says it again every few seconds.
            if (said.put(name, text) != text) tell(DeviceEvent.Found(name, text))
        }

        override fun gone(name: String) {
            addresses.remove(name)
            said.remove(name)
            tell(DeviceEvent.Gone(name))
        }

        override fun failed() = tell(DeviceEvent.NoNetwork)
    })

    init {
        thread(name = "nearby-door", isDaemon = true) {
            var call = 0L
            while (!door.isClosed) {
                Thread.sleep(BETWEEN_VISITORS_MS)
                val visitor = try {
                    door.accept()
                } catch (_: IOException) {
                    continue
                }
                if (!isLocal(visitor.inetAddress) || visitors.get() >= MOST_AT_ONCE) {
                    visitor.close()
                    continue
                }
                visitors.incrementAndGet()
                call += 1
                // It is said that somebody called before anything they say.
                calls[call] = Line()
                tell(DeviceEvent.Called(call))
                talk(call, connect = { visitor }, onEnd = { visitors.decrementAndGet() })
            }
        }
    }

    override fun announce(text: Map<String, String>) = bonjour.announce(port, text)

    override fun call(call: Long, name: String) {
        val near = addresses[name].orEmpty().take(MOST_ADDRESSES)
        calls[call] = Line()
        talk(call, connect = {
            near.firstNotNullOfOrNull { address ->
                val socket = Socket()
                runCatching { socket.apply { connect(address, CONNECT_WITHIN_MS) } }
                    .onFailure { runCatching { socket.close() } }
                    .getOrNull()
            }
        })
    }

    override fun send(call: Long, frame: ByteArray) = order(call, Order.Send(frame))

    override fun wait(call: Long, seconds: Long, longest: Int) {
        calls[call]?.longest = longest
        order(call, Order.Wait(seconds))
    }

    override fun hang(call: Long) = order(call, Order.Hang)

    override fun cut(call: Long) = order(call, Order.Cut)

    private fun order(call: Long, order: Order) {
        calls[call]?.orders?.put(order)
    }

    override fun close() {
        bonjour.close()
        runCatching { door.close() }
        sockets.forEach { runCatching { it.close() } }
        calls.values.forEach { it.orders.put(Order.Hang) }
        calls.clear()
    }

    /** Carries the frames of one call both ways, on threads of its own. */
    private fun talk(call: Long, connect: () -> Socket?, onEnd: () -> Unit = {}) {
        val line = calls[call] ?: Line()
        thread(name = "nearby-call", isDaemon = true) {
            val socket = connect()
            if (socket == null) {
                calls.remove(call)
                onEnd()
                tell(DeviceEvent.Closed(call))
                return@thread
            }
            sockets.add(socket)
            socket.tcpNoDelay = true
            socket.soTimeout = SILENT_FOR_MS
            val ear = thread(name = "nearby-ear", isDaemon = true) {
                try {
                    val from = DataInputStream(socket.getInputStream().buffered())
                    // What one frame comes to is done before the next one is read.
                    while (true) {
                        val frame = readFrame(from) { line.longest }
                        if (line.isOver) break
                        tell(DeviceEvent.Heard(call, frame))
                    }
                } catch (_: IOException) {
                    // The other device has said everything, or is gone.
                }
                runCatching { socket.close() }
                sockets.remove(socket)
                line.orders.put(Order.Hang)
                onEnd()
                tell(DeviceEvent.Closed(call))
            }
            try {
                val to = socket.getOutputStream()
                var wait = ANSWER_WITHIN_S
                while (!line.isOver) {
                    when (val order = line.orders.poll(wait, TimeUnit.SECONDS)) {
                        is Order.Send -> to.write(framed(order.frame))
                        is Order.Wait -> wait = order.seconds
                        // The other device closes its side when it has read
                        // everything. One that does not is not waited for.
                        Order.Hang -> {
                            line.isOver = true
                            socket.shutdownOutput()
                            ear.join(ANSWER_WITHIN_S * 1_000)
                        }
                        Order.Cut, null -> line.isOver = true
                    }
                }
            } catch (_: IOException) {
                // The other device is gone.
            }
            calls.remove(call)
            runCatching { socket.close() }
        }
    }

    companion object {
        const val SERVICE = "_ramble-sync._tcp"
        private const val CONNECT_WITHIN_MS = 4_000
        private const val ANSWER_WITHIN_S = 10L
        /** Longer than the longest wait anyone asks for. */
        private const val SILENT_FOR_MS = 240_000
        /**
         * Enough for a household. A stranger who opens many gets fewer: the
         * circle cuts one off when there are too many that it does not know.
         */
        private const val MOST_AT_ONCE = 8
        /** And no more than ten in a second, however often they come. */
        private const val BETWEEN_VISITORS_MS = 100L
        /** Nobody has more than a few addresses in one house. */
        private const val MOST_ADDRESSES = 4

        /** An address at home or at work, not on the internet. */
        fun isLocal(address: InetAddress?): Boolean =
            address is Inet4Address &&
                (address.isSiteLocalAddress || address.isLinkLocalAddress || address.isLoopbackAddress)

        fun framed(frame: ByteArray): ByteArray =
            java.nio.ByteBuffer.allocate(4 + frame.size).putInt(frame.size).put(frame).array()

        fun readFrame(from: DataInputStream, longest: Int) = readFrame(from) { longest }

        /** The most bytes are asked for when a frame is there: until it was called, nobody has said how many. */
        private fun readFrame(from: DataInputStream, longest: () -> Int): ByteArray {
            val length = from.readInt()
            if (length < 0 || length > longest()) throw IOException("a frame that is too long")
            // Grows as the bytes come, so a length alone takes no memory.
            val frame = java.io.ByteArrayOutputStream()
            val piece = ByteArray(16 * 1024)
            while (frame.size() < length) {
                val read = from.read(piece, 0, minOf(piece.size, length - frame.size()))
                if (read < 0) throw IOException("the end came first")
                frame.write(piece, 0, read)
            }
            return frame.toByteArray()
        }
    }
}

/** Bonjour, as Android speaks it. */
class SystemBonjour(context: Context, private val lines: Nearby.Lines) : Nearby.Bonjour {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val worker = Executors.newSingleThreadScheduledExecutor()

    /** What is on the air now, and what should be next. Only [worker] touches them. */
    private var registered: NsdManager.RegistrationListener? = null
    private var isBusy = false
    private var next: NsdServiceInfo? = null
    private var isClosed = false

    /** What was found, by its Bonjour name. Only [worker] touches it. */
    private val known = HashMap<String, NsdServiceInfo>()
    private val watched = HashMap<String, Any>()

    private val discovery = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(type: String) = Unit
        override fun onDiscoveryStopped(type: String) = Unit
        override fun onStopDiscoveryFailed(type: String, error: Int) = Unit
        override fun onStartDiscoveryFailed(type: String, error: Int) = lines.failed()

        override fun onServiceFound(info: NsdServiceInfo) = later {
            known[info.serviceName] = info
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) watch(info)
        }

        override fun onServiceLost(info: NsdServiceInfo) = later {
            known.remove(info.serviceName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) unwatch(info.serviceName)
            lines.gone(info.serviceName)
        }
    }

    init {
        if (manager == null) {
            lines.failed()
        } else {
            manager.discoverServices(Nearby.SERVICE, NsdManager.PROTOCOL_DNS_SD, discovery)
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                // Before Android 14 nobody says that the text of a service is
                // different, so it is read again every few seconds.
                worker.scheduleWithFixedDelay(::askAgain, 500, 3_000, TimeUnit.MILLISECONDS)
            }
        }
    }

    private fun later(work: () -> Unit) {
        runCatching { worker.execute { if (!isClosed) work() } }
    }

    override fun announce(port: Int, text: Map<String, String>) = later {
        next = NsdServiceInfo().apply {
            serviceName = text.getValue("i")
            serviceType = Nearby.SERVICE
            setPort(port)
            text.forEach { (key, said) -> setAttribute(key, said) }
        }
        register()
    }

    /** Android cannot change the text of a service, so the old one goes first. */
    private fun register() {
        if (isBusy) return
        val old = registered
        if (old != null) {
            if (next == null) return
            isBusy = true
            registered = null
            manager?.unregisterService(old)
            return
        }
        val info = next ?: return
        next = null
        isBusy = true
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) = settled(this)
            override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) = settled(null)
            override fun onServiceUnregistered(info: NsdServiceInfo) = settled(null)
            override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) = settled(null)
        }
        manager?.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    private fun settled(now: NsdManager.RegistrationListener?) = later {
        isBusy = false
        registered = now
        register()
    }

    private fun resolved(info: NsdServiceInfo) {
        val addresses = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            info.hostAddresses
        } else {
            @Suppress("DEPRECATION")
            listOfNotNull(info.host)
        }
        val text = info.attributes.mapValues { (_, said) -> said?.toString(Charsets.UTF_8).orEmpty() }
        lines.found(info.serviceName, addresses.map { InetSocketAddress(it, info.port) }, text)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun watch(info: NsdServiceInfo) {
        val name = info.serviceName
        if (name in watched) return
        val callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(error: Int) = later { watched.remove(name) }
            override fun onServiceUpdated(info: NsdServiceInfo) = later { resolved(info) }
            override fun onServiceLost() = Unit
            override fun onServiceInfoCallbackUnregistered() = Unit
        }
        watched[name] = callback
        manager?.registerServiceInfoCallback(info, worker, callback)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun unwatch(name: String) {
        (watched.remove(name) as? NsdManager.ServiceInfoCallback)?.let {
            runCatching { manager?.unregisterServiceInfoCallback(it) }
        }
    }

    private fun askAgain() {
        // Android resolves one service at a time, and says no to a second.
        known.values.forEach { info ->
            val answered = java.util.concurrent.CountDownLatch(1)
            @Suppress("DEPRECATION")
            manager?.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, error: Int) = answered.countDown()
                override fun onServiceResolved(info: NsdServiceInfo) {
                    resolved(info)
                    answered.countDown()
                }
            })
            answered.await(2, TimeUnit.SECONDS)
        }
    }

    override fun close() {
        runCatching {
            worker.execute {
                isClosed = true
                runCatching { manager?.stopServiceDiscovery(discovery) }
                registered?.let { runCatching { manager?.unregisterService(it) } }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    watched.keys.toList().forEach(::unwatch)
                }
                worker.shutdown()
            }
        }
    }
}
