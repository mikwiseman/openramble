package com.waiwai.openramble.model

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * The recording animation: a field of reeds, a red sun, and the voice as the
 * wind. A port of `apps/desktop/ui/reeds.js`, held to it by
 * `design/motion/golden.json`. The rules are in `design/motion/README.md`.
 *
 * A field is plain numbers. [step] moves it by a time and a loudness, and it
 * keeps no clock of its own.
 */
class ReedField private constructor(
    val width: Double,
    val height: Double,
    val size: Size,
    val reeds: List<Reed>,
) {
    enum class Size(val rows: List<Row>) {
        /** Three rows. Far reeds are fine and pale. */
        STAGE(
            listOf(
                Row(gap = 5.5, height = 0.52, width = 0.9, ink = 0.2, stiff = 74.0),
                Row(gap = 7.5, height = 0.66, width = 1.4, ink = 0.42, stiff = 56.0, ears = 0.1),
                Row(gap = 13.0, height = 0.8, width = 2.3, ink = 0.9, stiff = 42.0, ears = 0.22),
            ),
        ),

        /** One row, for the voice keyboard. */
        CAPSULE(listOf(Row(gap = 5.0, height = 0.8, width = 2.0, ink = 0.92, stiff = 90.0))),

        /** The statistics: one reed for each day. */
        DAYS(listOf(Row(gap = 0.0, height = 0.0, width = 0.0, ink = 0.95, stiff = 60.0))),
    }

    class Row(
        val gap: Double,
        val height: Double,
        val width: Double,
        val ink: Double,
        val stiff: Double,
        val ears: Double = 0.0,
    )

    enum class Phase { LISTENING, PAUSED, WRITING, RESTING }

    /** Where a reed lies when it has become a word. */
    class Place(val x: Double, val y: Double, val length: Double)

    class Reed(
        val x: Double,
        val across: Double,
        val depth: Int,
        val length: Double,
        val width: Double,
        val ear: Boolean,
        val stiff: Double,
        val own: Double,
    ) {
        /** Its place among all, from the left, 0 to 1: the first to lie down is the first word. */
        var turn = 0.0
            internal set
        var place = Place(0.0, 0.0, 0.0)
            internal set

        /** How many reeds of its row lie down as the same word. */
        var sharing = 1
            internal set
        var lean = 0.0
        internal var speed = 0.0
    }

    var time = 0.0
        private set

    /** 0 is bare ground, 1 the full field. */
    var grown = 0.0
        private set

    /** 0 the sun is up, 1 it has set. */
    var down = 0.0
        private set

    /** 0 the reeds stand, 1 they lie as lines of writing. */
    var lying = 0.0
        private set

    /** How loud the place is when nobody speaks close by. */
    var room = 0.0
        private set
    var level = 0.0

    /** In the statistics, the day that is read out: it stands in full ink. */
    var chosen = if (size == Size.DAYS) reeds.lastIndex else -1
    private var left = 0.0

    /** The loudness of the last second, newest first. */
    private val heard = FloatArray(128)

    /** A page that changes its size keeps the field it had, not a new spring. */
    fun goesOnFrom(other: ReedField) {
        time = other.time
        grown = other.grown
        down = other.down
        lying = other.lying
        room = other.room
        level = other.level
        other.heard.copyInto(heard)
        // Every reed goes on as the one that stood where it stands now.
        val before = other.reeds.sortedBy { it.across }
        if (before.isEmpty()) return
        var near = 0
        for (reed in reeds.sortedBy { it.across }) {
            while (near < before.lastIndex && abs(before[near + 1].across - reed.across) <= abs(before[near].across - reed.across)) near++
            reed.lean = before[near].lean
            reed.speed = before[near].speed
        }
    }

    /** The field stands as [phase] has it, and nothing but its own breath moves it. */
    fun isBreathing(phase: Phase): Boolean {
        val settled = phase == Phase.LISTENING && down == 0.0 || phase == Phase.PAUSED && down == 1.0
        return settled && grown == 1.0 && lying == 0.0 && level < 0.01 && reeds.all { abs(it.speed) < 0.15 }
    }

    /**
     * Whether another picture would differ from this one. Lines of writing lie
     * still, and so do bare ground and a paused field once the wind is gone: a
     * page that does not record comes to rest.
     */
    fun isMoving(phase: Phase): Boolean = when (phase) {
        Phase.RESTING -> grown > 0
        Phase.WRITING -> grown < 1 || lying < 1
        Phase.PAUSED -> !isBreathing(phase)
        Phase.LISTENING -> true
    }

    /** Moves the field on by [seconds]. [level] is loudness from 0 to 1. */
    fun step(seconds: Double, level: Double, phase: Phase) {
        left = min(left + seconds, 0.1)
        while (left >= TICK) {
            left -= TICK
            tick(if (phase == Phase.LISTENING) level.coerceIn(0.0, 1.0) else 0.0, phase)
        }
    }

    private fun tick(loud: Double, phase: Phase) {
        time += TICK
        grown = toward(grown, if (phase == Phase.RESTING) 0.0 else 1.0, TICK / if (size == Size.DAYS) DAYS else RISE)
        // At rest everything fades where it is: the sun does not come up to leave.
        if (phase != Phase.RESTING) {
            down = toward(down, if (phase == Phase.LISTENING) 0.0 else 1.0, TICK / SINK)
            lying = toward(lying, if (phase == Phase.WRITING) 1.0 else 0.0, TICK / SETTLE)
        }
        // Noise that never stops is not wind: only what rises above the room moves the reeds.
        room += (loud - room) * (if (loud > room) 0.0014 else 0.02)
        val wind = ((loud - room) / (1 - room)).coerceIn(0.0, 1.0)
        // A gust comes at once and leaves slowly.
        level += (wind - level) * (if (wind > level) 0.22 else 0.05)
        heard.copyInto(heard, 1, 0, heard.size - 1)
        heard[0] = level.toFloat()

        val calm = 1 - down
        for (reed in reeds) {
            val gust = loudness(reed.across * WIND + (2 - reed.depth) * 0.03)
            val breath = sin(time * 1.15 + reed.across * 7 + reed.depth) * 0.045 + sin(time * 2.3 + reed.own) * 0.012
            val flutter = sin(time * 11 + reed.own) * 0.1 * gust
            val goal = if (size == Size.DAYS) {
                sin(reed.own) * 0.06
            } else {
                (tanh(gust * 1.35) * LEAN + flutter) * calm + breath * (0.35 + 0.65 * calm)
            }
            // A light spring: it leans, swings back past straight, and settles.
            reed.speed += ((goal - reed.lean) * reed.stiff - reed.speed * 7.2) * TICK
            reed.lean += reed.speed * TICK
        }
    }

    /** A hand moves through the days at [x], [speed] points a second: the reeds there give way. */
    fun brush(x: Double, speed: Double) {
        val push = (speed / width).coerceIn(-3.0, 3.0) * 2.2
        for (reed in reeds) {
            val near = (reed.x - x) / (width * 0.035)
            reed.speed = (reed.speed + push * exp(-near * near)).coerceIn(-9.0, 9.0)
        }
    }

    /** For who asked the phone for no animations: the field is simply there, as [phase] leaves it. */
    fun standAtOnce(phase: Phase = Phase.LISTENING) {
        grown = if (phase == Phase.RESTING) 0.0 else 1.0
        if (phase != Phase.RESTING) {
            down = if (phase == Phase.LISTENING) 0.0 else 1.0
            lying = if (phase == Phase.WRITING) 1.0 else 0.0
        }
        for (reed in reeds) {
            reed.lean = 0.0
            reed.speed = 0.0
        }
    }

    /** Whether nothing moves any more. */
    val still: Boolean get() = grown == 1.0 && reeds.all { abs(it.speed) < 0.002 }

    /** How loud it was [ago] seconds ago, between the two nearest samples. */
    private fun loudness(ago: Double): Double {
        val at = (ago / TICK).coerceIn(0.0, heard.size - 2.0)
        val whole = floor(at).toInt()
        return mix(heard[whole].toDouble(), heard[whole + 1].toDouble(), at - whole)
    }

    companion object {
        /** The springs always move in steps of this size. */
        private const val TICK = 1.0 / 120

        /** Seconds a gust needs to cross the field. */
        private const val WIND = 0.62

        /** The furthest a reed bends, in radians. */
        private const val LEAN = 0.95

        /** Seconds for the statistics to grow. */
        private const val DAYS = 1.1

        /** Seconds for the field to grow, to lie down as writing, and for the sun to set. */
        private const val RISE = 0.42
        const val SETTLE = 0.8
        private const val SINK = 0.5

        fun mix(from: Double, to: Double, amount: Double): Double = from + (to - from) * amount

        /** The wind on a field that hears nothing: a light gust every eight seconds. */
        fun breeze(time: Double): Double = 0.34 * max(0.0, sin(time * 0.8 - 0.6)).pow(6)

        fun ease(amount: Double): Double = amount * amount * (3 - 2 * amount)

        private fun toward(value: Double, goal: Double, by: Double) =
            if (value < goal) min(goal, value + by) else max(goal, value - by)

        fun plant(width: Double, height: Double, size: Size, seed: Int = 7): ReedField {
            val next = Chance(seed)
            val reeds = mutableListOf<Reed>()
            val swell = DoubleArray(3) { next() * 6.28 }
            val stage = size == Size.STAGE
            size.rows.forEachIndexed { depth, row ->
                val edge = if (stage) row.gap * 3 else -row.gap / 2
                var x = -edge
                while (x <= width + edge) {
                    val at = x + if (stage) (next() - 0.5) * row.gap * 0.9 else 0.0
                    val across = at / width
                    // Slow swells in the heights give the field a skyline of its own.
                    val skyline = 0.8 + 0.11 * sin(across * 5.1 + swell[depth]) +
                        0.07 * sin(across * 13.7 + swell[(depth + 1) % 3])
                    reeds += Reed(
                        x = at,
                        across = across,
                        depth = depth,
                        length = height * row.height * skyline * (0.72 + 0.4 * next()),
                        width = row.width * (0.8 + 0.4 * next()),
                        ear = next() < row.ears,
                        stiff = row.stiff * (0.85 + 0.3 * next()),
                        own = next() * 6.28,
                    )
                    x += row.gap
                }
            }
            val places = writing(reeds.size, width, height, stage, next)
            reeds.sortedBy { it.x }.forEachIndexed { turn, reed ->
                reed.place = places[turn]
                reed.turn = turn.toDouble() / reeds.size
            }
            reeds.groupBy { it.depth to it.place }.values.forEach { word -> word.forEach { it.sharing = word.size } }
            return ReedField(width, height, size, reeds)
        }

        /** The lines of writing the reeds lie down as, each word as wide as a word is. */
        private fun writing(count: Int, width: Double, height: Double, stage: Boolean, next: Chance): List<Place> {
            val lines = if (stage) 5 else 1
            // Lines longer than this are hard to read, so a wide window keeps margins.
            val inset = if (stage) max(width * 0.07, (width - 712) / 2) else width * 0.05
            val space = if (stage) 7 else 4
            val line = width - inset * 2
            val words = mutableListOf<Place>()
            for (row in 0 until lines) {
                val full = line * if (row == lines - 1 && lines > 1) 0.46 else 0.86 + 0.14 * next()
                var x = 0.0
                while (x < full) {
                    val long = min(full - x, line * (0.06 + 0.15 * next()))
                    if (long > 6) words += Place(inset + x, height * if (stage) 0.32 + row * 0.075 else 0.5, long)
                    x += long + space
                }
            }
            return List(count) { words[floor(it.toDouble() / count * words.size).toInt()] }
        }

        /**
         * The statistics: one reed for each day, as tall as the words spoken that day.
         * A day without words is only a short stub, and the best day carries an ear.
         * No sound moves this field, only a hand ([brush]).
         */
        fun plantDays(words: List<Long>, width: Double, height: Double, seed: Int = 7): ReedField {
            val next = Chance(seed)
            val best = max(1L, words.maxOrNull() ?: 0L)
            val gap = width / words.size
            return ReedField(
                width, height, Size.DAYS,
                words.mapIndexed { day, count ->
                    Reed(
                        x = (day + 0.5) * gap,
                        across = (day + 0.5) / words.size,
                        depth = 0,
                        length = if (count > 0) height * (0.1 + 0.78 * sqrt(count.toDouble() / best)) else 5.0,
                        width = (gap * 0.3).coerceIn(1.2, 4.0) * if (count > 0) 1.0 else 0.7,
                        ear = count == best,
                        stiff = 60 * (0.85 + 0.3 * next()),
                        own = next() * 6.28,
                    )
                },
            )
        }
    }
}

/** A repeatable random number in 0..<1: the same field grows on every platform. */
internal class Chance(seed: Int) {
    private var state = seed

    operator fun invoke(): Double {
        state += 0x6d2b79f5
        var mixed = (state xor (state ushr 15)) * (1 or state)
        mixed = (mixed + (mixed xor (mixed ushr 7)) * (61 or mixed)) xor mixed
        return (mixed xor (mixed ushr 14)).toUInt().toDouble() / 4294967296.0
    }
}

/** What a reed looks like now: three points, and how far it has lain down. One is used for every reed of a picture. */
class ReedShape(
    var footX: Double = 0.0,
    var footY: Double = 0.0,
    var bellyX: Double = 0.0,
    var bellyY: Double = 0.0,
    var tipX: Double = 0.0,
    var tipY: Double = 0.0,
    var thick: Double = 0.0,
    var taper: Double = 0.0,
    var ink: Double = 0.0,
    var grown: Double = 0.0,
    var lying: Double = 0.0,
)

/** Where [reed] is, written into [shape], or null while nothing of it has grown. */
fun ReedField.shape(reed: ReedField.Reed, shape: ReedShape): ReedShape? {
    val days = size == ReedField.Size.DAYS
    // The field grows outward from the middle, where the sun comes up. The
    // days grow as they came: the first one first.
    val grownHere = if (days) grown * 1.8 - reed.across * 0.8 else grown * 1.7 - abs(reed.across - 0.5) * 1.4
    val up = ReedField.ease(grownHere.coerceIn(0.0, 1.0))
    if (up <= 0) return null
    // Each reed lies down in its turn, first to last, as writing does.
    val flat = ReedField.ease((lying * 1.6 - reed.turn * 0.6).coerceIn(0.0, 1.0))
    val lean = ReedField.mix(reed.lean + if (days) (1 - up) * 0.6 else 0.0, PI / 2, flat)
    val low = ReedField.mix(lean, lean * 0.22, 1 - flat)
    val long = ReedField.mix(reed.length * up, reed.place.length, flat)
    val ground = height * when (size) {
        ReedField.Size.STAGE -> 1.01
        ReedField.Size.DAYS -> 0.995
        ReedField.Size.CAPSULE -> 0.97
    }
    val x = ReedField.mix(reed.x, reed.place.x, flat)
    val y = ReedField.mix(ground, reed.place.y, flat)
    // A leaning reed turns its face to the light, so a gust is a bright wave.
    val light = if (reed === reeds.getOrNull(chosen)) {
        1.0
    } else {
        (if (days) 0.4 else 0.46) + 0.54 * (abs(reed.lean) * 1.6).coerceIn(0.0, 1.0)
    }
    val ink = size.rows[reed.depth].ink * light * ReedField.mix(1.0, 0.6, down) * up
    return shape.also {
        it.footX = x
        it.footY = y
        it.bellyX = x + sin(low) * long * 0.56
        it.bellyY = y - cos(low) * long * 0.56
        it.tipX = x + sin(lean) * long
        it.tipY = y - cos(lean) * long
        it.thick = ReedField.mix(reed.width, if (size == ReedField.Size.STAGE) 5.0 else 3.0, flat)
        it.taper = ReedField.mix(0.3, 1.0, flat)
        it.ink = ReedField.mix(ink, 0.1, flat)
        it.grown = up
        it.lying = flat
    }
}
