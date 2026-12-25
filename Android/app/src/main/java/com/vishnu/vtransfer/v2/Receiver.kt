package com.vishnu.vtransfer.v2

import java.io.EOFException
import java.io.File
import java.io.IOException
import java.net.SocketException
import java.net.SocketTimeoutException
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/** What the app's UI decides or is told. Called from network threads. */
interface ReceiverHooks {
    fun currentPin(): String
    fun confirmPairing(peerName: String, code: String): Boolean
    fun acceptOffer(peerName: String, offer: Offer): Boolean
    fun onProgress(transferId: String, received: Long, total: Long) {}
    fun onFileSaved(transferId: String, file: File) {}
    fun onProblem(transferId: String, message: String) {}
    fun onBusy(busy: Boolean) {}
    /** Polled while receiving; return true to stop. The sender is told (CANCEL) and the partial files are deleted. */
    fun shouldCancel(transferId: String): Boolean = false
}

/** v2 receiver (protocol-v2.md). One thread per connection. */
class Receiver(
    private val dir: File,
    private val me: Hello,
    private val identity: TlsIdentity,
    private val trust: TrustStore,
    private val hooks: ReceiverHooks,
    private val preallocator: Preallocator = SetLengthPreallocator
) {
    @Volatile private var server: SSLServerSocket? = null

    companion object {
        const val ACK_INTERVAL = 16L * 1024 * 1024
        const val IDLE_MS = 120_000
        const val MIN_CHUNK = 1 shl 20
        const val MAX_CHUNK = 4 shl 20
    }

    fun start(port: Int = 52343, bindAll: Boolean = true): Int {
        dir.mkdirs()
        val s = identity.serverSocket(port, bindAll)
        server = s
        Thread({
            while (!s.isClosed) {
                val sock = try { s.accept() as SSLSocket } catch (e: IOException) { break }
                Thread({ try { handle(sock) } catch (_: Exception) { } finally { try { sock.close() } catch (_: Exception) {} } }, "wl-rx-conn").start()
            }
        }, "wl-rx-accept").apply { isDaemon = true }.start()
        return s.localPort
    }

    fun stop() { try { server?.close() } catch (_: IOException) {} }

    private fun handle(sock: SSLSocket) {
        val c = Conn.accept(sock)
        val hello = Hello.parse(expect(c, Wire.HELLO, 10_000).payload)
        if (hello.protocolVersion < 2) { c.error("protocol", "v2 required"); return }
        val fp = c.peerFpHex
        val state = trust.check(hello.deviceId, fp)
        if (state == TrustStore.State.IDENTITY_CHANGED) {
            c.error("identity_changed", "this device's identity changed since pairing")
            hooks.onProblem("", "A device you paired with now has a different identity. It was refused. Remove it from trusted devices and pair again if this is expected.")
            return
        }
        c.send(Wire.HELLO, me.copy(paired = state == TrustStore.State.TRUSTED).toJson())
        var trusted = state == TrustStore.State.TRUSTED
        var attempts = 0
        while (true) {
            val f = c.recv(IDLE_MS)
            when (f.type) {
                Wire.PAIR_REQ -> {
                    attempts++
                    val pin = parseJson(f.payload).getString("pin").trim()
                    if (!java.security.MessageDigest.isEqual(pin.toByteArray(), hooks.currentPin().toByteArray())) {
                        c.send(Wire.PAIR_RESP, json("accepted" to false, "reason" to "bad_pin"))
                        if (attempts >= 3) return
                        continue
                    }
                    val code = Sas.code(identity.fingerprint, c.peerFp)
                    if (hooks.confirmPairing(hello.deviceName, code)) {
                        trust.add(TrustStore.Device(hello.deviceId, hello.deviceName, fp))
                        trusted = true
                        c.send(Wire.PAIR_RESP, json("accepted" to true))
                    } else {
                        c.send(Wire.PAIR_RESP, json("accepted" to false, "reason" to "not_confirmed"))
                        return
                    }
                }
                Wire.OFFER -> {
                    if (!trusted) {
                        c.send(Wire.OFFER_RESP, OfferResp("", false, "not_paired").toJson())
                        return
                    }
                    runTransfer(c, hello, fp, Offer.parse(f.payload))
                    return
                }
                Wire.PING -> c.send(Wire.PONG)
                Wire.JOIN -> { c.error("unsupported", "parallel connections are not enabled on this device"); return }
                else -> { c.error("protocol", "unexpected message"); return }
            }
        }
    }

    private fun expect(c: Conn, type: Int, timeoutMs: Int): Wire.Frame {
        val f = c.recv(timeoutMs)
        if (f.type != type) throw ProtocolException("unexpected message")
        return f
    }

    private fun runTransfer(c: Conn, hello: Hello, fp: String, offer: Offer) {
        val cs = offer.chunkSize
        val tidOk = offer.transferId.length == 32 && offer.transferId.all { it.isDigit() || it in 'a'..'f' || it in 'A'..'F' }
        if (cs < MIN_CHUNK || cs > MAX_CHUNK || Integer.bitCount(cs) != 1 || !tidOk || offer.files.isEmpty()) {
            c.error("protocol", "bad offer"); return
        }
        if (!hooks.acceptOffer(hello.deviceName, offer)) {
            c.send(Wire.OFFER_RESP, OfferResp(offer.transferId, false, "declined").toJson()); return
        }
        // Free space BEFORE accepting.
        val remaining = offer.files.sumOf { PartFile.remainingIfOpened(dir, offer.transferId, fp, it, cs) }
        val needed = remaining + Space.margin(dir)
        val free = Space.free(dir)
        if (free < needed) {
            c.send(Wire.OFFER_RESP, OfferResp(offer.transferId, false, "no_space", neededBytes = needed, freeBytes = free).toJson())
            hooks.onProblem(offer.transferId, NoSpaceException(needed, free).message!!)
            return
        }
        val parts = ArrayList<PartFile?>()
        try {
            for (f in offer.files) parts += PartFile.open(dir, offer.transferId, fp, f, cs, preallocator)
        } catch (e: NoSpaceException) {
            parts.filterNotNull().filter { !it.resumed }.forEach { it.discard() }
            parts.filterNotNull().filter { it.resumed }.forEach { it.close() }
            val f2 = Space.free(dir)
            c.send(Wire.OFFER_RESP, OfferResp(offer.transferId, false, "no_space", neededBytes = needed, freeBytes = f2).toJson())
            hooks.onProblem(offer.transferId, NoSpaceException(needed, f2).message!!)
            return
        }
        val missing = offer.files.indices.associate { offer.files[it].index to parts[it]!!.map.missing() }
        c.send(Wire.OFFER_RESP, OfferResp(offer.transferId, true, files = missing).toJson())

        hooks.onBusy(true)
        try {
            receiveLoop(c, offer, parts)
            c.close()
        } catch (e: NoSpaceException) {
            val msg = "The receiving device ran out of space during the transfer. Free up space and send again; it will continue where it stopped."
            hooks.onProblem(offer.transferId, msg)
            c.error("no_space", msg)
        } catch (e: CancelledException) {
            c.close()
        } catch (e: SocketTimeoutException) {
        } catch (e: EOFException) {
        } catch (e: SocketException) {
        } finally {
            parts.filterNotNull().forEach { try { it.flush() } catch (_: IOException) {}; it.close() }
            hooks.onBusy(false)
        }
    }

    private fun receiveLoop(c: Conn, offer: Offer, parts: ArrayList<PartFile?>) {
        val indexOf = offer.files.withIndex().associate { it.value.index to it.index }
        val sinceFlush = LongArray(parts.size)
        var connBytes = 0L
        var connUnflushed = 0L
        val total = offer.totalSize
        val base = parts.filterNotNull().sumOf { it.map.doneBytes() }
        var now = 0L
        var lastProgress = 0L
        while (true) {
            val f = c.recv(IDLE_MS)
            when (f.type) {
                Wire.DATA -> {
                    if (hooks.shouldCancel(offer.transferId)) {
                        c.send(Wire.CANCEL, org.json.JSONObject().put("transferId", offer.transferId).put("reason", "cancelled").toString().toByteArray())
                        for (k in parts.indices) { parts[k]?.discard(); parts[k] = null }
                        // Keep reading until the sender hangs up, so it reads CANCEL before we close.
                        val until = System.currentTimeMillis() + 5000
                        try { while (System.currentTimeMillis() < until) { if (c.recv((until - System.currentTimeMillis()).coerceAtLeast(1).toInt()).type == -1) break } } catch (_: Exception) {}
                        throw CancelledException()
                    }
                    val h = Wire.decodeDataHeader(f.payload)
                    val i = indexOf[h.file] ?: throw ProtocolException("unknown file")
                    val part = parts[i] ?: continue
                    val len = f.payload.size - Wire.DATA_HEADER_LEN
                    if (Crc32c.compute(f.payload, Wire.DATA_HEADER_LEN, len) != h.crc) {
                        c.send(Wire.NACK, json("file" to h.file, "offset" to h.offset, "length" to len.toLong(), "reason" to "crc"))
                        continue
                    }
                    part.writeChunk(h.offset, f.payload, len, h.crc)
                    part.advanceHash()
                    sinceFlush[i] = sinceFlush[i] + len.toLong(); connUnflushed += len.toLong(); now += len.toLong()
                    if (sinceFlush[i] >= ACK_INTERVAL) {
                        part.flush()
                        sinceFlush[i] = 0
                        connBytes += connUnflushed; connUnflushed = 0
                        c.send(Wire.ACK, json("file" to h.file, "durable" to part.map.doneBytes(), "conn" to connBytes))
                    }
                    val t = System.currentTimeMillis()
                    if (t - lastProgress > 250) { lastProgress = t; hooks.onProgress(offer.transferId, base + now, total) }
                }
                Wire.FILE_END -> {
                    val o = parseJson(f.payload)
                    val file = o.getInt("file")
                    val i = indexOf[file] ?: throw ProtocolException("unknown file")
                    val part = parts[i]
                    if (part == null) { c.send(Wire.FILE_RESULT, json("file" to file, "ok" to true)); continue }
                    part.flush()
                    sinceFlush[i] = 0
                    connBytes += connUnflushed; connUnflushed = 0
                    c.send(Wire.ACK, json("file" to file, "durable" to part.map.doneBytes(), "conn" to connBytes))
                    if (!part.map.complete()) {
                        c.send(Wire.FILE_RESULT, json("file" to file, "ok" to false, "missing" to rangesJson(part.map.missing())))
                        continue
                    }
                    if (part.hashHex { c.send(Wire.PING) }.equals(o.getString("sha256"), ignoreCase = true)) {
                        val saved = part.finish()
                        parts[i] = null
                        hooks.onFileSaved(offer.transferId, saved)
                        c.send(Wire.FILE_RESULT, json("file" to file, "ok" to true))
                    } else {
                        val bad = part.recheckCrcs()
                        if (bad.isEmpty()) {
                            part.discard(); parts[i] = null
                            hooks.onProblem(offer.transferId, "The file changed on the other device while it was being sent. Send it again.")
                            c.send(Wire.FILE_RESULT, json("file" to file, "ok" to false, "reason" to "source_changed"))
                        } else {
                            c.send(Wire.FILE_RESULT, json("file" to file, "ok" to false, "missing" to rangesJson(part.map.missing())))
                        }
                    }
                }
                Wire.DONE -> { hooks.onProgress(offer.transferId, total, total); return }
                Wire.CANCEL -> {
                    // The sender stopped on purpose: delete what arrived, so nothing half-done is left.
                    for (k in parts.indices) { parts[k]?.discard(); parts[k] = null }
                    hooks.onProblem(offer.transferId, "The other device cancelled the transfer.")
                    return
                }
                Wire.PING -> c.send(Wire.PONG)
                Wire.PONG -> {}
                Wire.ERROR -> return
                else -> { c.error("protocol", "unexpected message"); return }
            }
        }
    }
}
