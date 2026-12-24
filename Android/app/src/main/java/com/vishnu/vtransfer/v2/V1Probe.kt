package com.vishnu.vtransfer.v2

import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer

/**
 * Version negotiation on the v1 port (protocol-v2.md section 2): sends a v1 HELLO saying
 * protocolVersion 2 and returns the peer's v2 port, or null if the peer is an old v1 app.
 */
object V1Probe {
    private const val V1_MAGIC = 0x41455448
    private val BANNER = "AETHERLINK_NAME:".toByteArray(Charsets.US_ASCII)

    fun v1Frame(type: Int, payload: ByteArray): ByteArray =
        ByteBuffer.allocate(8 + payload.size).putInt(V1_MAGIC).put(1).put(type.toByte()).putShort(payload.size.toShort()).put(payload).array()

    fun probe(host: String, v1Port: Int, me: Hello, v2Port: Int): Int? {
        Socket().use { s ->
            s.tcpNoDelay = true
            s.connect(InetSocketAddress(host, v1Port), 4000)
            val input = s.getInputStream()
            val pending = java.io.ByteArrayOutputStream()
            // Old Android receivers send a text banner first.
            s.soTimeout = 300
            readSome(input, pending, 256)
            var bytes = pending.toByteArray()
            if (startsWithPrefix(bytes, BANNER)) {
                s.soTimeout = 300
                while (bytes.indexOf('\n'.code.toByte()) < 0 && bytes.size < 256) {
                    val b = try { input.read() } catch (e: SocketTimeoutException) { -1 }
                    if (b < 0) break
                    pending.write(b); bytes = pending.toByteArray()
                }
                val nl = bytes.indexOf('\n'.code.toByte())
                bytes = if (nl >= 0) bytes.copyOfRange(nl + 1, bytes.size) else ByteArray(0)
            }
            val hello = org.json.JSONObject(String(me.toJson(), Charsets.UTF_8)).put("protocolVersion", 2).put("v2Port", v2Port)
            s.getOutputStream().write(v1Frame(0x01, hello.toString().toByteArray(Charsets.UTF_8)))
            s.getOutputStream().flush()
            val buf = java.io.ByteArrayOutputStream().apply { write(bytes) }
            val deadline = System.currentTimeMillis() + 2000
            s.soTimeout = 200
            while (System.currentTimeMillis() < deadline) {
                val b = buf.toByteArray()
                if (b.size >= 8) {
                    val bb = ByteBuffer.wrap(b)
                    if (bb.int != V1_MAGIC) return null
                    bb.get(); val type = bb.get().toInt()
                    val len = bb.short.toInt() and 0xFFFF
                    if (b.size >= 8 + len) {
                        if (type != 0x01) return null
                        val o = org.json.JSONObject(String(b, 8, len, Charsets.UTF_8))
                        return if (o.optInt("protocolVersion", 1) >= 2 && o.has("v2Port")) o.getInt("v2Port") else null
                    }
                }
                if (!readSome(input, buf, 4096)) return null
            }
            return null // old Mac apps ignore HELLO
        }
    }

    /** Returns false on EOF. */
    private fun readSome(input: InputStream, out: java.io.ByteArrayOutputStream, max: Int): Boolean {
        val tmp = ByteArray(max)
        return try {
            val n = input.read(tmp)
            if (n < 0) false else { out.write(tmp, 0, n); true }
        } catch (e: SocketTimeoutException) { true } catch (e: IOException) { false }
    }

    private fun startsWithPrefix(b: ByteArray, prefix: ByteArray): Boolean {
        if (b.isEmpty()) return false
        val n = minOf(b.size, prefix.size)
        for (i in 0 until n) if (b[i] != prefix[i]) return false
        return true
    }
}
