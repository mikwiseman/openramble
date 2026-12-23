package com.waiwai.openramble.model

import java.time.DayOfWeek
import java.time.LocalDate
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * A year of one person's speaking as a page of writing that nobody can read:
 * one reed for every day, a week is a word and a month is a line. The more was
 * said that day, the taller the reed. The longer the person spoke in one breath,
 * the deeper it bends. Nothing in it says what was said. A port of
 * `apps/desktop/ui/poster.js`, held to it by `design/motion/golden.json`.
 */
class Year internal constructor(
    val width: Double,
    val height: Double,
    val reeds: List<Reed>,
    /**
     * Stands where the tip of the best day is. It is the recording light, on
     * the day on which the most words were spoken into an open microphone.
     */
    val sun: Sun?,
    /** Where the writing begins and ends, and the line its caption stands on. */
    val left: Double,
    val right: Double,
    val base: Double,
) {
    class Reed(
        val x: Double,
        val y: Double,
        val length: Double,
        val lean: Double,
        val width: Double,
        val ink: Double,
        /** Its place among all, from the first day, 0 to 1. */
        val turn: Double,
    ) {
        /** What it looks like while the page is written: [grown] goes from 0, an empty page, to 1. */
        fun stand(grown: Double): ReedShape {
            val up = risen(grown, turn)
            val long = length * up
            val low = lean * 0.3
            return ReedShape(
                footX = x,
                footY = y,
                bellyX = x + sin(low) * long * 0.52,
                bellyY = y - cos(low) * long * 0.52,
                tipX = x + sin(lean) * long,
                tipY = y - cos(lean) * long,
                thick = width,
                taper = 0.3,
                ink = ink,
                grown = up,
                lying = 0.0,
            )
        }
    }

    class Sun(val x: Double, val y: Double, val radius: Double, val turn: Double)

    companion object {
        /** The picture, in points. It is saved at twice that. */
        const val WIDTH = 1080.0
        const val HEIGHT = 1350.0
    }
}

/**
 * The page of [days], which go from the first of a month to the last one there
 * is, without a gap ([RambleStats.year]). Up to twelve months fit it.
 */
fun plantYear(days: List<DailyActivity>, width: Double = Year.WIDTH, height: Double = Year.HEIGHT, seed: Int = 7): Year {
    val next = Chance(seed)
    val months = days.distinctBy { it.day / 100 }.size
    val space = 1.2 // between two weeks, in days
    val side = width * 0.1
    // The last reeds bend beyond the line: they get a little room there.
    val step = (width * 0.97 - side * 2) / (31 + 4.4 * space)
    // One month alone is large, and a whole year is a full page.
    val row = min(height * 0.76 / months, step * 17)
    val top = height * 0.09 + (height * 0.76 - row * months) * 0.55
    val tall = min(row * 1.55, step * 20)
    val best = max(1L, days.maxOf { it.words })
    val breaths = days.filter { it.words > 0 }.map { it.breath }.sorted()
    val usual = breaths.getOrNull(breaths.size / 2) ?: 1.0

    var line = 0
    var along = 0.0
    val reeds = days.mapIndexed { at, day ->
        if (at > 0 && day.day / 100 != days[at - 1].day / 100) {
            line += 1
            along = 0.0
        } else if (at > 0 && day.isMonday) {
            along += space
        }
        val x = side + (along + 0.5) * step
        val y = top + row * (line + 1)
        val turn = at.toDouble() / days.size
        along += 1
        if (day.words == 0L) {
            // A day without words is a dot.
            Year.Reed(x, y, length = step * 0.1, lean = 0.0, width = step * 0.16, ink = 0.35, turn = turn)
        } else {
            val much = sqrt(day.words.toDouble() / best)
            val wind = day.breath / (day.breath + usual)
            val length = tall * (0.12 + 0.88 * much) * (0.96 + 0.08 * next())
            val lean = 0.08 + wind * wind + (next() - 0.5) * 0.08
            // At the end of a line it bends no further than the page goes.
            val end = ((width - side * 0.7 - x) / length).coerceIn(0.0, 1.0)
            Year.Reed(x, y, length, min(lean, asin(end)), width = step * (0.3 + 0.24 * much), ink = 0.62 + 0.38 * much, turn = turn)
        }
    }

    val radius = (row * 0.62).coerceIn(width * 0.05, width * 0.085)
    val sun = reeds.getOrNull(days.indexOfFirst { it.words == best })?.let { chief ->
        Year.Sun(
            x = min(chief.x + sin(chief.lean) * chief.length * 0.9, width - radius - side * 0.3),
            y = max(chief.y - cos(chief.lean) * chief.length * 0.9, radius + side * 0.3),
            radius = radius,
            turn = chief.turn,
        )
    }
    return Year(width, height, reeds, sun, left = side, right = width - side, base = height * 0.93)
}

/** How many words the person said in one breath that day. */
private val DailyActivity.breath get() = words.toDouble() / max(1, takes)

/** On a Monday a new word begins. */
private val DailyActivity.isMonday get() = LocalDate.of(day / 10_000, day / 100 % 100, day % 100).dayOfWeek == DayOfWeek.MONDAY
