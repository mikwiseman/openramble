package com.waiwai.openramble.system

/**
 * Sound kept only in memory: 16-bit samples in blocks of one minute. A long take is never moved as a whole,
 * so it needs no second copy of itself to grow.
 */
class PcmBlocks(
    private val blockSamples: Int = WavFile.SAMPLE_RATE * 60,
    private val mayGrow: (Long) -> Boolean = MemoryRoom::mayGrow,
) {
    private val blocks = ArrayList<ShortArray>()

    @get:Synchronized
    var size = 0
        private set

    /** Takes the first [count] of [samples]. `false` when the memory ran out: what fitted before is kept. */
    @Synchronized
    fun append(samples: ShortArray, count: Int): Boolean {
        var from = 0
        while (from < count) {
            if (size == blocks.size * blockSamples) {
                if (blocks.isNotEmpty() && !mayGrow(blockSamples * 2L)) return false
                blocks += try {
                    ShortArray(blockSamples)
                } catch (_: OutOfMemoryError) {
                    return false
                }
            }
            val at = size % blockSamples
            val part = minOf(count - from, blockSamples - at)
            samples.copyInto(blocks.last(), at, from, from + part)
            from += part
            size += part
        }
        return true
    }

    /** The samples from [from] up to [to], in [-1, 1]. */
    @Synchronized
    fun floats(from: Int, to: Int): FloatArray =
        FloatArray(to - from) { i -> blocks[(from + i) / blockSamples][(from + i) % blockSamples] / 32768f }

    @Synchronized
    fun wipe() {
        blocks.forEach { it.fill(0) }
        blocks.clear()
        size = 0
    }
}

/** How much memory a recording may take before what is left is needed to write its words down. */
object MemoryRoom {
    private const val RESERVE_BYTES = 64L * 1024 * 1024

    fun mayGrow(bytes: Long): Boolean {
        val runtime = Runtime.getRuntime()
        fun fits() = fits(bytes, runtime.maxMemory(), runtime.totalMemory() - runtime.freeMemory())
        if (fits()) return true
        // What counts as used can be rubbish that was not collected yet.
        runtime.gc()
        return fits()
    }

    fun fits(bytes: Long, max: Long, used: Long): Boolean =
        used + bytes <= max - minOf(RESERVE_BYTES, max / 3)
}
