package com.waiwai.openramble.system

/** Whether something failed because the phone has no free space left. Android names the kind only in its message. */
internal fun Throwable.meansFullDisk(): Boolean =
    generateSequence(this) { it.cause }.take(8).any { it.message.orEmpty().contains("ENOSPC") }
