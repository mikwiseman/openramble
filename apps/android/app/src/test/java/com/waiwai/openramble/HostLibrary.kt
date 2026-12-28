package com.waiwai.openramble

import org.junit.Assume.assumeTrue
import java.io.File

/** The native library as `cargo build` leaves it for the computer that runs the tests. */
internal object HostLibrary {
    private val NAMES = listOf("libopenramble_android.so", "libopenramble_android.dylib")

    fun load() {
        val library = File("../native/target/debug").listFiles { file -> file.name in NAMES }.orEmpty().firstOrNull()
        assumeTrue("cargo build in apps/android/native first", library != null)
        System.load(library!!.absolutePath)
        // The app loads it by name, which only a phone can.
        Class.forName("com.waiwai.openramble.engine.NativeBridge").getDeclaredField("loaded").apply {
            isAccessible = true
            setBoolean(null, true)
        }
    }
}
