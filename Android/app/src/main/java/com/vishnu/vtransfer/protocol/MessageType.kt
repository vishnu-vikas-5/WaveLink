package com.vishnu.vtransfer.protocol

enum class MessageType(val rawValue: Byte) {
    HELLO(0x01.toByte()),
    PAIR_REQ(0x02.toByte()),
    PAIR_RESP(0x03.toByte()),
    TRANSFER_REQ(0x04.toByte()),
    TRANSFER_RESP(0x05.toByte()),
    FILE_META(0x06.toByte()),
    FILE_CHUNK(0x07.toByte()),
    CHUNK_ACK(0x08.toByte()),
    RESUME_REQ(0x09.toByte()),
    RESUME_RESP(0x0A.toByte()),
    TRANSFER_DONE(0x0B.toByte()),
    CANCEL(0x0C.toByte()),
    ERROR(0x0D.toByte()),
    TRANSFER_DONE_ACK(0x0E.toByte());

    companion object {
        fun fromByte(value: Byte): MessageType? {
            return entries.find { it.rawValue == value }
        }
    }
}
