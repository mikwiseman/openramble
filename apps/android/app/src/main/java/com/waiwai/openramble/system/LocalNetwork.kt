package com.waiwai.openramble.system

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat

/** Whether Ramble may look for the person's other devices on the local network. */
enum class NetworkAccess { ALLOWED, NOT_ASKED, DENIED }

/**
 * From Android 17 on, an app that is made for it asks before it reaches devices on the local network.
 * One made for Android 16 is not held to it and must not declare the permission, so it joins the manifest
 * together with the target. Until then everything here answers "allowed".
 */
object LocalNetwork {
    const val PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
    const val ANDROID_17 = 37

    fun mustAsk(sdk: Int, target: Int): Boolean = sdk >= ANDROID_17 && target >= ANDROID_17

    fun isAllowed(context: Context): Boolean =
        !mustAsk(Build.VERSION.SDK_INT, context.applicationInfo.targetSdkVersion) ||
            ContextCompat.checkSelfPermission(context, PERMISSION) == PackageManager.PERMISSION_GRANTED

    /** What the page says after a look at the permission: a "no" stays one until it is allowed. */
    fun access(allowed: Boolean, before: NetworkAccess): NetworkAccess = when {
        allowed -> NetworkAccess.ALLOWED
        before == NetworkAccess.DENIED -> NetworkAccess.DENIED
        else -> NetworkAccess.NOT_ASKED
    }
}
