package com.waiwai.openramble.system

import java.lang.ref.WeakReference

/** The system can reuse an input connection after a field change. The session itself
 * identifies one uninterrupted edit, without keeping the host's editor alive.
 */
internal class ImeEditorSession<T : Any> {
    private var active: WeakReference<T>? = null

    fun start(connection: T?, restarting: Boolean) {
        if (!restarting || current(connection) == null) {
            active = connection?.let { WeakReference(it) }
        }
    }

    fun finish() {
        active = null
    }

    fun current(connection: T?): WeakReference<T>? {
        if (connection == null || connection !== active?.get()) finish()
        return active
    }
}
