package com.vishnu.vtransfer.protocol

import java.nio.ByteBuffer
import java.nio.ByteOrder

data class FrameHeader(
    val version: Byte = CURRENT_VERSION,
    val messageType: MessageType,
    val payloadLength: Short
) {
    companion object {
        const val MAGIC: Int = 0x41455448 // "AETH"
        const val CURRENT_VERSION: Byte = 1
        const val HEADER_SIZE: Int = 8

        fun decode(bytes: ByteArray): FrameHeader? {
            if (bytes.size < HEADER_SIZE) return null
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
            val magic = buffer.int
            if (magic != MAGIC) return null

            val version = buffer.get()
            val msgTypeByte = buffer.get()
            val messageType = MessageType.fromByte(msgTypeByte) ?: return null
            val payloadLength = buffer.short

            return FrameHeader(version, messageType, payloadLength)
        }
    }

    fun encode(): ByteArray {
        val buffer = ByteBuffer.allocate(HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        buffer.putInt(MAGIC)
        buffer.put(version)
        buffer.put(messageType.rawValue)
        buffer.putShort(payloadLength)
        return buffer.array()
    }
}

data class Frame(
    val header: FrameHeader,
    val payload: ByteArray
) {
    companion object {
        fun create(messageType: MessageType, payload: ByteArray): Frame {
            val len = payload.size.coerceAtMost(0xFFFF).toShort()
            val header = FrameHeader(messageType = messageType, payloadLength = len)
            return Frame(header, payload)
        }
    }

    fun encode(): ByteArray {
        val headerBytes = header.encode()
        val result = ByteArray(headerBytes.size + payload.size)
        System.arraycopy(headerBytes, 0, result, 0, headerBytes.size)
        System.arraycopy(payload, 0, result, headerBytes.size, payload.size)
        return result
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (javaClass != other?.javaClass) return false
        other as Frame
        if (header != other.header) return false
        if (!payload.contentEquals(other.payload)) return false
        return true
    }

    override fun hashCode(): Int {
        var result = header.hashCode()
        result = 31 * result + payload.contentHashCode()
        return result
    }
}
