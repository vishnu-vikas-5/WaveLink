package com.vishnu.vtransfer.v2

import java.io.DataInputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest

/** Protocol v2 framing (see /protocol/protocol-v2.md section 5). Pure JVM, no Android APIs. */
object Wire {
    const val MAGIC = 0x41455448
    const val VERSION: Byte = 2
    const val HEADER_LEN = 12
    const val MAX_PAYLOAD = 8 * 1024 * 1024
    const val DATA_HEADER_LEN = 16

    const val HELLO = 0x01
    const val PAIR_REQ = 0x02
    const val PAIR_RESP = 0x03
    const val OFFER = 0x04
    const val OFFER_RESP = 0x05
    const val DATA = 0x07
    const val ACK = 0x08
    const val NACK = 0x09
    const val FILE_END = 0x0A
    const val FILE_RESULT = 0x0B
    const val CANCEL = 0x0C
    const val ERROR = 0x0D
    const val DONE = 0x0E
    const val PING = 0x0F
    const val PONG = 0x10
    const val JOIN = 0x11

    class Frame(val type: Int, val payload: ByteArray)

    fun header(type: Int, length: Int): ByteArray =
        ByteBuffer.allocate(HEADER_LEN).putInt(MAGIC).put(VERSION).put(type.toByte()).putShort(0).putInt(length).array()

    fun encode(type: Int, payload: ByteArray): ByteArray = header(type, payload.size) + payload

    /** Returns (type, length) or throws on bad magic, version or size. */
    fun decodeHeader(b: ByteArray): Pair<Int, Int> {
        if (b.size < HEADER_LEN) throw ProtocolException("short header")
        val buf = ByteBuffer.wrap(b)
        if (buf.int != MAGIC) throw ProtocolException("bad magic")
        if (buf.get() != VERSION) throw ProtocolException("unsupported version")
        val type = buf.get().toInt() and 0xFF
        buf.short
        val len = buf.int
        if (len < 0 || len > MAX_PAYLOAD) throw ProtocolException("frame too large")
        return type to len
    }

    fun readFrame(input: DataInputStream): Frame {
        val h = ByteArray(HEADER_LEN)
        input.readFully(h)
        val (type, len) = decodeHeader(h)
        val p = ByteArray(len)
        input.readFully(p)
        return Frame(type, p)
    }

    /** Writes header + parts as one frame. Caller synchronizes writers. */
    fun writeFrame(out: OutputStream, type: Int, vararg parts: ByteArray) {
        var len = 0
        for (p in parts) len += p.size
        if (len > MAX_PAYLOAD) throw ProtocolException("payload too large")
        out.write(header(type, len))
        for (p in parts) out.write(p)
    }

    fun dataHeader(file: Int, offset: Long, crc: Int): ByteArray =
        ByteBuffer.allocate(DATA_HEADER_LEN).putInt(file).putLong(offset).putInt(crc).array()

    data class DataHeader(val file: Int, val offset: Long, val crc: Int)

    fun decodeDataHeader(p: ByteArray): DataHeader {
        if (p.size < DATA_HEADER_LEN) throw ProtocolException("short DATA")
        val b = ByteBuffer.wrap(p)
        return DataHeader(b.int, b.long, b.int)
    }

    fun hex(b: ByteArray): String = b.joinToString("") { "%02x".format(it) }

    fun unhex(s: String): ByteArray = ByteArray(s.length / 2) { i -> s.substring(2 * i, 2 * i + 2).toInt(16).toByte() }

    fun sha256(b: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(b)
}

class ProtocolException(message: String) : IOException(message)

/** CRC-32C (Castagnoli), slicing-by-8. java.util.zip.CRC32C is not on every Android version. */
object Crc32c {
    private val T = Array(8) { IntArray(256) }

    init {
        for (i in 0 until 256) {
            var c = i
            repeat(8) { c = if (c and 1 != 0) (c ushr 1) xor 0x82F63B78.toInt() else c ushr 1 }
            T[0][i] = c
        }
        for (k in 1 until 8) for (i in 0 until 256) {
            val prev = T[k - 1][i]
            T[k][i] = (prev ushr 8) xor T[0][prev and 0xFF]
        }
    }

    fun compute(b: ByteArray, off: Int = 0, len: Int = b.size - off): Int {
        var crc = -1
        var i = off
        val end = off + len
        val t0 = T[0]; val t1 = T[1]; val t2 = T[2]; val t3 = T[3]
        val t4 = T[4]; val t5 = T[5]; val t6 = T[6]; val t7 = T[7]
        while (end - i >= 8) {
            val lo = crc xor ((b[i].toInt() and 0xFF) or ((b[i + 1].toInt() and 0xFF) shl 8) or
                ((b[i + 2].toInt() and 0xFF) shl 16) or ((b[i + 3].toInt() and 0xFF) shl 24))
            crc = t7[lo and 0xFF] xor t6[(lo ushr 8) and 0xFF] xor t5[(lo ushr 16) and 0xFF] xor t4[lo ushr 24] xor
                t3[b[i + 4].toInt() and 0xFF] xor t2[b[i + 5].toInt() and 0xFF] xor
                t1[b[i + 6].toInt() and 0xFF] xor t0[b[i + 7].toInt() and 0xFF]
            i += 8
        }
        while (i < end) {
            crc = (crc ushr 8) xor t0[(crc xor b[i].toInt()) and 0xFF]
            i++
        }
        return crc.inv()
    }
}

object Sas {
    /** 6-digit verification code from the two certificate fingerprints (32 bytes each). */
    fun code(a: ByteArray, b: ByteArray): String {
        val (lo, hi) = if (compareUnsigned(a, b) <= 0) a to b else b to a
        val md = MessageDigest.getInstance("SHA-256")
        md.update("WaveLink-SAS-v1".toByteArray(Charsets.US_ASCII))
        md.update(lo)
        md.update(hi)
        val d = md.digest()
        val n = ByteBuffer.wrap(d, 0, 4).int.toLong() and 0xFFFFFFFFL
        return "%06d".format(n % 1_000_000)
    }

    fun display(code: String) = if (code.length == 6) code.substring(0, 3) + " " + code.substring(3) else code

    private fun compareUnsigned(a: ByteArray, b: ByteArray): Int {
        for (i in 0 until minOf(a.size, b.size)) {
            val x = a[i].toInt() and 0xFF
            val y = b[i].toInt() and 0xFF
            if (x != y) return x - y
        }
        return a.size - b.size
    }
}

object Names {
    /** Safe bare file name from a sender-supplied name (no path traversal). */
    fun sanitize(name: String): String {
        val base = name.replace('\\', '/').substringAfterLast('/')
        val cleaned = buildString { base.forEach { c -> if (c.code >= 0x20 && c.code != 0x7F) append(c) } }.trim()
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") return "file"
        val bytes = cleaned.toByteArray(Charsets.UTF_8)
        if (bytes.size <= 255) return cleaned
        var end = 255
        // Back off to a UTF-8 character boundary.
        while (end > 0 && (bytes[end].toInt() and 0xC0) == 0x80) end--
        return String(bytes, 0, end, Charsets.UTF_8)
    }
}
