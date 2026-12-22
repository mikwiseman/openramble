package com.waiwai.openramble

import com.waiwai.openramble.system.LocalNetwork
import com.waiwai.openramble.system.NetworkAccess
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Android 17 asks the person before an app that is made for it reaches the devices around it. */
class LocalNetworkTest {
    @Test
    fun onlyAnAppMadeForAndroid17Asks() {
        assertFalse(LocalNetwork.mustAsk(sdk = 36, target = 37))
        assertFalse(LocalNetwork.mustAsk(sdk = 37, target = 36))
        assertTrue(LocalNetwork.mustAsk(sdk = 37, target = 37))
    }

    /** Asked without the declaration Android says no at once, and declared too early it takes away what works. */
    @Test
    fun theManifestDeclaresItTogetherWithTheTarget() {
        val target = Regex("""targetSdk = (\d+)""").find(File("build.gradle.kts").readText())!!.groupValues[1].toInt()
        val declares = LocalNetwork.PERMISSION in File("src/main/AndroidManifest.xml").readText()
        assertEquals(target >= LocalNetwork.ANDROID_17, declares)
    }

    @Test
    fun aNoIsRememberedUntilItIsAllowedInSettings() {
        assertEquals(NetworkAccess.NOT_ASKED, LocalNetwork.access(allowed = false, before = NetworkAccess.ALLOWED))
        assertEquals(NetworkAccess.DENIED, LocalNetwork.access(allowed = false, before = NetworkAccess.DENIED))
        assertEquals(NetworkAccess.ALLOWED, LocalNetwork.access(allowed = true, before = NetworkAccess.DENIED))
    }
}
