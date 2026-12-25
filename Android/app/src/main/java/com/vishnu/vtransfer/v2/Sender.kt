package com.vishnu.vtransfer.v2

import java.io.IOException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.TreeMap
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class PairingException(message: String) : IOException(message)
class RefusedException(val code: String, message: String) : IOException(message)
/** Stopped on purpose, by this device's Cancel button or the other device's. */
class CancelledException : IOException("Cancelled.")

interface SenderHooks {
    /** Show the verification code; return true when the user confirms it matches the other screen. */
    fun confirmPairing(peerName: String, code: String): Boolean = false
    fun onProgress(durable: Long, total: Long) {}
}

data class SendOptions(
    val me: Hello,
    val chunkSize: Int = 1 shl 20,
    val transferId: String? = null,
    val pin: String? = null,
    /** Test-only: drop the connection after this many DATA bytes. */
    val abortAfterBytes: Long? = null,
    /** Test-only: flip a byte of this chunk the first time it is sent. */
    val corruptChunk: Long? = null,
    /** Set to true to stop: the receiver is told (CANCEL) and deletes the partial files. */
    val cancel: java.util.concurrent.atomic.AtomicBoolean? = null
)

data class SendStats(val transferId: String, var dataBytesSent: Long = 0, var resentChunks: Long = 0, var nacks: Long = 0, var skippedBytes: Long = 0)

/** v2 sender (protocol-v2.md). Blocking: run it on a background thread. */
class Sender(private val identity: TlsIdentity, private val trust: TrustStore) {
    companion object {
        const val WINDOW = 64L * 1024 * 1024
        fun newTransferId(): String = Wire.hex(ByteArray(16).also { SecureRandom().nextBytes(it) })
    }

    fun send(host: String, port: Int, sources: List<Source>, o: SendOptions, hooks: SenderHooks): SendStats {
        val c = identity.connect(host, port)
        try {
            c.send(Wire.HELLO, o.me.copy(paired = null).toJson())
            val hf = c.recv(10_000)
            if (hf.type == Wire.ERROR) throw refused(hf.payload)
            if (hf.type != Wire.HELLO) throw ProtocolException("expected HELLO")
            val peer = Hello.parse(hf.payload)
            val fp = c.peerFpHex
            val view = trust.check(peer.deviceId, fp)
            if (view == TrustStore.State.IDENTITY_CHANGED) throw PairingException("This device's identity changed since you paired. It may be a different device.")
            if (!(view == TrustStore.State.TRUSTED && peer.paired == true)) {
                val pin = o.pin ?: throw PairingException("Pairing needed: enter the PIN shown on the other device.")
                c.send(Wire.PAIR_REQ, json("pin" to pin))
                val localOk = hooks.confirmPairing(peer.deviceName, Sas.code(identity.fingerprint, c.peerFp))
                val pr = c.recv(120_000)
                if (pr.type != Wire.PAIR_RESP) throw ProtocolException("expected PAIR_RESP")
                val accepted = parseJson(pr.payload).getBoolean("accepted")
                if (!accepted || !localOk) throw PairingException("Pairing was not confirmed.")
                trust.add(TrustStore.Device(peer.deviceId, peer.deviceName, fp))
            }
            val tid = o.transferId ?: newTransferId()
            val files = sources.mapIndexed { i, s -> OfferFile(i, s.name, s.size, s.modified) }
            c.send(Wire.OFFER, Offer(tid, o.chunkSize, files, files.sumOf { it.size }).toJson())
            val rf = c.recv(300_000)
            if (rf.type == Wire.ERROR) throw refused(rf.payload)
            val resp = OfferResp.parse(rf.payload)
            if (!resp.accepted) {
                if (resp.reason == "no_space") throw NoSpaceException(resp.neededBytes ?: 0, resp.freeBytes ?: 0)
                throw RefusedException(resp.reason ?: "declined", "The other device declined (${resp.reason ?: "declined"}).")
            }
            val st = SendStats(tid)
            val events = LinkedBlockingQueue<Wire.Frame>()
            val reader = Thread({
                try { while (true) events.put(c.recv(600_000)) } catch (_: Exception) { events.put(Wire.Frame(-1, ByteArray(0))) }
            }, "wl-tx-events").apply { isDaemon = true; start() }
            val w = Window(files.size, files.sumOf { it.size })
            for ((i, src) in sources.withIndex()) {
                val missing = resp.files[i] ?: emptyList()
                st.skippedBytes += src.size - missing.sumOf { it[1] - it[0] }
                sendFile(c, i, src, o, missing, events, st, w, hooks)
            }
            c.send(Wire.DONE, json("transferId" to tid))
            events.poll(5, TimeUnit.SECONDS)
            reader.interrupt()
            return st
        } finally {
            c.close()
        }
    }

    private class Window(n: Int, val total: Long) {
        var sent = 0L
        var acked = 0L
        val durable = LongArray(n)
    }

    private fun refused(p: ByteArray): IOException {
        val o = parseJson(p)
        return RefusedException(o.optString("code"), o.optString("message"))
    }

    /** Handle one event; returns the FILE_RESULT JSON if that is what it was. */
    private fun onEvent(f: Wire.Frame, file: Int, resend: TreeMap<Long, Long>, st: SendStats, w: Window, hooks: SenderHooks, c: Conn): org.json.JSONObject? {
        when (f.type) {
            Wire.ACK -> {
                val a = parseJson(f.payload)
                w.acked = maxOf(w.acked, a.getLong("conn"))
                val fi = a.getInt("file")
                if (fi in w.durable.indices) w.durable[fi] = maxOf(w.durable[fi], a.getLong("durable"))
                hooks.onProgress(w.durable.sum(), w.total)
            }
            Wire.NACK -> {
                val n = parseJson(f.payload)
                st.nacks++
                if (n.getInt("file") == file) resend[n.getLong("offset")] = n.getLong("length")
                w.acked += n.getLong("length")
            }
            Wire.FILE_RESULT -> return parseJson(f.payload)
            Wire.PING -> c.send(Wire.PONG)
            Wire.PONG -> {}
            Wire.ERROR -> throw refused(f.payload)
            Wire.CANCEL -> throw CancelledException()
            -1 -> throw IOException("connection closed")
            else -> throw ProtocolException("unexpected message while sending")
        }
        return null
    }

    private fun sendFile(
        c: Conn, file: Int, src: Source, o: SendOptions, missing: List<LongArray>,
        events: LinkedBlockingQueue<Wire.Frame>, st: SendStats, w: Window, hooks: SenderHooks
    ) {
        val cs = o.chunkSize
        val full = missing.size == 1 && missing[0][0] == 0L && missing[0][1] == src.size
        val chunks = ArrayBlockingQueue<Any>(8) // Pair<Long, ByteArray>, Throwable, or END
        val END = Any()
        var sha: String? = null
        val hashDone = Object()
        // Reader: missing chunks in order, hashing as it goes when sending the whole file.
        Thread({
            try {
                val md = MessageDigest.getInstance("SHA-256")
                var hashed = 0L
                for (r in missing) {
                    var off = r[0]
                    while (off < r[1]) {
                        val len = minOf(r[1] - off, cs.toLong()).toInt()
                        val buf = ByteArray(Wire.DATA_HEADER_LEN + len)
                        src.readAt(off, buf, Wire.DATA_HEADER_LEN, len)
                        if (full && off == hashed) { md.update(buf, Wire.DATA_HEADER_LEN, len); hashed += len }
                        chunks.put(off to buf)
                        off += len
                    }
                }
                if (full) synchronized(hashDone) { sha = Wire.hex(md.digest()); hashDone.notifyAll() }
                chunks.put(END)
            } catch (e: Throwable) { chunks.put(e) }
        }, "wl-tx-read").apply { isDaemon = true; start() }
        if (!full) Thread({
            val h = try { hashSource(src) } catch (e: IOException) { "error" }
            synchronized(hashDone) { sha = h; hashDone.notifyAll() }
        }, "wl-tx-hash").apply { isDaemon = true; start() }

        val resend = TreeMap<Long, Long>()
        var corrupted = false
        fun sendChunk(off: Long, buf: ByteArray) {
            if (o.cancel?.get() == true) {
                try { c.send(Wire.CANCEL, org.json.JSONObject().put("transferId", st.transferId).put("reason", "cancelled").toString().toByteArray()) } catch (_: IOException) {}
                // Wait for the receiver to hang up, so closing does not reset the connection before it reads CANCEL.
                val until = System.currentTimeMillis() + 5000
                while (true) {
                    val left = until - System.currentTimeMillis()
                    if (left <= 0) break
                    val e = events.poll(left, TimeUnit.MILLISECONDS) ?: break
                    if (e.type == -1) break
                }
                throw CancelledException()
            }
            val len = buf.size - Wire.DATA_HEADER_LEN
            val crc = Crc32c.compute(buf, Wire.DATA_HEADER_LEN, len)
            System.arraycopy(Wire.dataHeader(file, off, crc), 0, buf, 0, Wire.DATA_HEADER_LEN)
            if (o.corruptChunk == off / cs && !corrupted) {
                corrupted = true
                val bad = buf.copyOf(); bad[Wire.DATA_HEADER_LEN] = (bad[Wire.DATA_HEADER_LEN].toInt() xor 0xFF).toByte()
                c.send(Wire.DATA, bad)
            } else c.send(Wire.DATA, buf)
            st.dataBytesSent += len
            w.sent += len
            val limit = o.abortAfterBytes
            if (limit != null && st.dataBytesSent >= limit) { c.close(); throw IOException("connection closed (test fault)") }
        }
        fun drainResends() {
            while (resend.isNotEmpty()) {
                val e = resend.pollFirstEntry()!!
                val buf = ByteArray(Wire.DATA_HEADER_LEN + e.value.toInt())
                src.readAt(e.key, buf, Wire.DATA_HEADER_LEN, e.value.toInt())
                st.resentChunks++
                sendChunk(e.key, buf)
            }
        }

        while (true) {
            val item = chunks.take()
            if (item === END) break
            if (item is Throwable) throw IOException("could not read the file", item)
            @Suppress("UNCHECKED_CAST") val pair = item as Pair<Long, ByteArray>
            val (off, buf) = pair
            while (w.sent - minOf(w.acked, w.sent) >= WINDOW) {
                val f = events.poll(120, TimeUnit.SECONDS) ?: throw IOException("receiver stopped answering")
                if (onEvent(f, file, resend, st, w, hooks, c) != null) throw ProtocolException("early FILE_RESULT")
            }
            while (true) { val f = events.poll() ?: break; onEvent(f, file, resend, st, w, hooks, c) }
            drainResends()
            sendChunk(off, buf)
        }
        // Wait for the hash, keeping the connection alive.
        var hash = ""
        while (true) {
            synchronized(hashDone) { if (sha == null) hashDone.wait(5000) }
            val s = sha
            if (s != null) { hash = s; break }
            while (true) { val f = events.poll() ?: break; onEvent(f, file, resend, st, w, hooks, c) }
            c.send(Wire.PING)
        }
        if (hash == "error") throw IOException("could not read the file")
        while (true) {
            drainResends()
            c.send(Wire.FILE_END, json("file" to file, "sha256" to hash))
            var result: org.json.JSONObject? = null
            while (result == null) {
                val f = events.poll(600, TimeUnit.SECONDS) ?: throw IOException("receiver stopped answering")
                result = onEvent(f, file, resend, st, w, hooks, c)
            }
            if (result.getBoolean("ok")) return
            if (result.optString("reason") == "source_changed") throw RefusedException("source_changed", "The file changed while it was being sent. Send it again.")
            for (r in parseRanges(result.optJSONArray("missing"))) {
                var off = r[0]
                while (off < r[1]) { val len = minOf(r[1] - off, cs.toLong()); resend[off] = len; off += len }
            }
            if (resend.isEmpty()) throw ProtocolException("receiver rejected the file without saying why")
        }
    }

    fun hashSource(src: Source): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(4 shl 20)
        var off = 0L
        while (off < src.size) {
            val len = minOf(src.size - off, buf.size.toLong()).toInt()
            src.readAt(off, buf, 0, len)
            md.update(buf, 0, len)
            off += len
        }
        return Wire.hex(md.digest())
    }

    /** Retries with the same transfer ID so each attempt resumes (Wi-Fi drop, app restart on the other side). */
    fun sendWithRetry(host: String, port: Int, sources: List<Source>, o: SendOptions, hooks: SenderHooks, attempts: Int = 30, pauseMs: Long = 1000): SendStats {
        var opts = o.copy(transferId = o.transferId ?: newTransferId())
        var last: IOException? = null
        repeat(attempts) {
            try {
                return send(host, port, sources, opts, hooks)
            } catch (e: PairingException) { throw e
            } catch (e: RefusedException) { throw e
            } catch (e: NoSpaceException) { throw e
            } catch (e: CancelledException) { throw e
            } catch (e: IOException) {
                last = e
                opts = opts.copy(abortAfterBytes = null, corruptChunk = null)
                Thread.sleep(pauseMs)
            }
        }
        throw last ?: IOException("could not send")
    }
}
