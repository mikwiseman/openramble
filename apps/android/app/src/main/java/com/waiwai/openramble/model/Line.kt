package com.waiwai.openramble.model

import com.waiwai.openramble.system.WavFile
import java.io.File
import java.io.IOException
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The line a voice leaves: a small row of reeds for one recording. Every reed is
 * its own moment, as tall as the voice was loud then, so what one sees is how it
 * was said, and never what was said. A port of `apps/desktop/ui/line.js`, held to
 * it by `design/motion/golden.json`. The rules are in `design/motion/README.md`.
 */
class Line internal constructor(val width: Double, val height: Double, val reeds: List<Reed>) {
    class Reed(val x: Double, val length: Double, val width: Double, val lean: Double, val ink: Double)

    /**
     * Where reed [at] stands. While the line plays, [played] of it has been heard, 0 to 1: that part is
     * dark and the rest is pale, and a gust goes through the reeds at that place. The line of a new
     * recording grows, [grown] 0 to 1, from its first reed to its last. With [isStill], for who asked
     * the phone for no animations, no reed moves.
     */
    fun stand(at: Int, played: Double? = null, grown: Double = 1.0, isStill: Boolean = false): ReedShape {
        val reed = reeds[at]
        val turn = (at + 0.5) / reeds.size
        val up = if (isStill) 1.0 else risen(grown, turn)
        val long = reed.length * up
        val away = if (played == null || isStill) Double.POSITIVE_INFINITY else (turn - played) * reeds.size / 1.8
        val high = reed.lean + 0.34 * exp(-away * away)
        val low = high * 0.3
        val y = height - 1
        return ReedShape(
            footX = reed.x,
            footY = y,
            bellyX = reed.x + sin(low) * long * 0.52,
            bellyY = y - cos(low) * long * 0.52,
            tipX = reed.x + sin(high) * long,
            tipY = y - cos(high) * long,
            thick = reed.width,
            taper = 0.35,
            ink = if (played == null || turn <= played) reed.ink else reed.ink * 0.36,
            grown = up,
            lying = 0.0,
        )
    }

    companion object {
        /** Points between two reeds. */
        const val GAP = 3.0

        /** Points, and no reed is taller. */
        const val HEIGHT = 22.0

        /** Reeds in the shortest line: with fewer it is no line. */
        const val SHORT = 12

        /** Reeds in the longest one, from 39 seconds on. */
        const val LONG = 100
    }
}

/** How far the reed at [turn] of its row, 0 to 1, is out of the ground: the first grows first. */
internal fun risen(grown: Double, turn: Double): Double = ReedField.ease(((grown * 1.25 - turn) * 5).coerceIn(0.0, 1.0))

/**
 * How many reeds a recording of [seconds] leaves: 36 for five seconds, 51 for
 * ten. Twice as long is not twice as wide, or an hour would leave a dictation
 * nothing.
 */
fun reedsIn(seconds: Double): Int =
    floor((16 * sqrt(max(0.0, seconds))).coerceIn(Line.SHORT.toDouble(), Line.LONG.toDouble()) + 0.5).toInt()

/**
 * The wind of a recording: how loud each of its equal parts is, first to last, in half decibels below the
 * loudest a file can hold. 0 is that, and 255 is silence. There are as many parts as the line has reeds,
 * within [reeds]. Empty when [sound] is no recording that can be read. [goOn] is asked before every part,
 * and may throw: an hour of sound is not read to its end for a row that has left the screen.
 */
fun windOf(sound: File, reeds: IntRange = Line.SHORT..Line.LONG, goOn: () -> Unit = {}): List<Double> = try {
    WavFile.Reader.open(sound)?.use { file ->
        val count = reedsIn(file.samples.toDouble() / file.sampleRate).coerceIn(reeds)
        fun start(part: Int) = (part.toLong() * file.samples / count).toInt()
        if (file.samples < count) return@use null
        List(count) { part ->
            goOn()
            val power = file.power(start(part), start(part + 1))
            if (power == 0.0) 255.0 else floor(-20 * log10(power) + 0.5).coerceIn(0.0, 255.0)
        }
    }.orEmpty()
} catch (_: IOException) {
    emptyList()
}

/** The value that [share] of all of them lie below. */
private fun List<Double>.below(share: Double): Double = sorted()[min(lastIndex, floor(size * share).toInt())]

/** This wind in [count] parts, where a row has no room for all of it. */
private fun List<Double>.fewer(count: Int): List<Double> {
    if (size <= count) return this
    return List(count) { at ->
        val part = subList(at * size / count, (at + 1) * size / count)
        -20 * log10(part.sumOf { 10.0.pow(-it / 20) } / part.size)
    }
}

/**
 * How far each moment stands out of its recording, 0 to a little over 1. The
 * loud part of a recording is its own measure, so a quiet microphone leaves as
 * clear a line as a close one. A sound that never changes, such as a fan, does
 * not stand out of itself: it leaves none.
 */
fun gusts(wind: List<Double>): List<Double> {
    val loudness = wind.map { 10.0.pow(-it / 40) }
    val loud = loudness.below(0.95)
    val quiet = loudness.below(0.1)
    val changes = min(1.0, 2 * (1 - quiet / loud))
    return loudness.map { changes * ((it - quiet * 0.8) / (loud - quiet * 0.8)).coerceIn(0.0, 1.15).pow(0.6) }
}

/**
 * The line of a recording with this [wind]. A row with less [room] than the
 * line is long gets one of fewer reeds.
 */
fun plantLine(
    wind: List<Double>,
    room: Double = Double.POSITIVE_INFINITY,
    height: Double = Line.HEIGHT,
    gap: Double = Line.GAP,
    seed: Int = 7,
): Line {
    val next = Chance(seed)
    val parts = wind.fewer(max(Line.SHORT, floor(room / gap).toInt()))
    val reeds = gusts(parts).mapIndexed { at, gust ->
        Line.Reed(
            x = (at + 0.5) * gap,
            // Silence is a stub and a voice is a reed: the louder, the taller, the darker and the deeper.
            length = height * (0.1 + 0.9 * gust) * (0.92 + 0.16 * next()),
            width = 1.5 * (0.7 + 0.5 * gust) * (0.9 + 0.2 * next()),
            lean = 0.12 + 0.55 * gust + (next() - 0.5) * 0.1,
            ink = min(1.0, 0.35 + 0.65 * gust),
        )
    }
    return Line(reeds.size * gap, height, reeds)
}
