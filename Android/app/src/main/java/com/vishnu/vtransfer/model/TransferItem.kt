package com.vishnu.vtransfer.model

enum class TransferDirection {
    SENDING,
    RECEIVING
}

enum class TransferState {
    IN_PROGRESS,
    COMPLETED,
    FAILED,
    CANCELLED
}

data class TransferItem(
    val id: String,
    val fileName: String,
    val isIncoming: Boolean = false,
    val totalBytes: Long = 1024L,
    val bytesTransferred: Long = 0L,
    val state: TransferState = TransferState.IN_PROGRESS,
    val speedBytesPerSec: Double = 0.0,
    /** When this run started (ms since 1970), for the timer. */
    val startedAtMs: Long = 0L,
    /** How long it took, once it ended. */
    val tookSecs: Double? = null,
    /** Why it stopped, when it did not finish. */
    val message: String? = null,
    /** Whether the Cancel button can stop it (encrypted v2 transfers). */
    val cancellable: Boolean = false
) {
    /** Elapsed time while running, or the total time once it ended. */
    fun elapsedSecs(nowMs: Long = System.currentTimeMillis()): Double =
        tookSecs ?: if (startedAtMs > 0) (nowMs - startedAtMs) / 1000.0 else 0.0

    /** Estimated time left at the current speed, or null if it cannot be told. */
    val secsLeft: Double?
        get() = if (state == TransferState.IN_PROGRESS && speedBytesPerSec > 0 && bytesTransferred < totalBytes)
            (totalBytes - bytesTransferred) / speedBytesPerSec else null

    val fractionComplete: Float
        get() = if (totalBytes > 0) (bytesTransferred.toFloat() / totalBytes.toFloat()).coerceIn(0f, 1f) else 0f
}

/** "4:12" or "1:02:05". */
fun clockText(secs: Double): String {
    val t = maxOf(0L, Math.round(secs))
    val h = t / 3600; val m = (t % 3600) / 60; val s = t % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
}
