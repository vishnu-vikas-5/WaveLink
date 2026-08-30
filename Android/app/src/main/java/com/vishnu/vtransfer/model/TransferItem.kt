package com.vishnu.vtransfer.model

enum class TransferDirection {
    SENDING,
    RECEIVING
}

enum class TransferState {
    IN_PROGRESS,
    COMPLETED,
    FAILED
}

data class TransferItem(
    val id: String,
    val fileName: String,
    val isIncoming: Boolean = false,
    val totalBytes: Long = 1024L,
    val bytesTransferred: Long = 0L,
    val state: TransferState = TransferState.IN_PROGRESS,
    val speedBytesPerSec: Double = 0.0
) {
    val fractionComplete: Float
        get() = if (totalBytes > 0) (bytesTransferred.toFloat() / totalBytes.toFloat()).coerceIn(0f, 1f) else 0f
}
