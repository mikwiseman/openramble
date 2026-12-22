package com.waiwai.openramble

import com.waiwai.openramble.system.WavFile
import java.io.File

/** A whole recording in memory, as only a test may have it. */
internal fun WavFile.readAsFloats(file: File): FloatArray =
    WavFile.Reader.open(file)?.use { it.read(0, it.samples) } ?: FloatArray(0)

internal fun WavFile.writeFloats(file: File, samples: FloatArray) {
    WavFile.Writer(file, WavFile.SAMPLE_RATE).use { out ->
        samples.forEach(out::add)
        out.finish(file)
    }
}

internal fun WavFile.resampleLinear(input: FloatArray, fromRate: Int, toRate: Int): FloatArray {
    if (input.isEmpty() || fromRate == toRate) return input
    val out = FloatArray(((input.size.toLong() * toRate) / fromRate).toInt().coerceAtLeast(1))
    val ratio = fromRate.toDouble() / toRate.toDouble()
    for (i in out.indices) {
        val source = i * ratio
        val at = source.toInt().coerceIn(0, input.lastIndex)
        val next = (at + 1).coerceAtMost(input.lastIndex)
        out[i] = input[at] + (input[next] - input[at]) * (source - at).toFloat()
    }
    return out
}
