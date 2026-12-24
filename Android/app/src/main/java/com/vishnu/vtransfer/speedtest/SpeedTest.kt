package com.vishnu.vtransfer.speedtest

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean

/**
 * WaveLink speed test (see /protocol/speedtest.md).
 * Sends generated data (no disk read) to a peer on port 52344; the peer discards it
 * and reports what arrived. Pure java.net, no Android APIs. Logs no addresses.
 */
data class SpeedTestResult(val bytesReceived: Long, val microseconds: Long) {
    /** MB/s with MB = 10^6 bytes. */
    val megabytesPerSecond: Double
        get() = if (microseconds <= 0) 0.0 else bytesReceived / (microseconds / 1_000_000.0) / 1_000_000.0

    /** Minutes to move 20 GB (20 x 10^9 bytes) at this speed. */
    val minutesFor20GB: Double
        get() = if (megabytesPerSecond <= 0) Double.POSITIVE_INFINITY else 20e9 / (megabytesPerSecond * 1_000_000) / 60

    val passes20MinuteTarget: Boolean get() = minutesFor20GB <= 20
    val meets10MinuteGoal: Boolean get() = minutesFor20GB <= 10

    val verdict: String
        get() = if (megabytesPerSecond <= 0) "No data arrived. Target 20 min: FAIL."
        else "At this speed, 20 GB takes %.1f minutes. Target 20 min: %s.".format(
            java.util.Locale.US, minutesFor20GB, if (passes20MinuteTarget) "PASS" else "FAIL"
        )
}

class SpeedTestException(message: String) : IOException(message)

class SpeedTest {
    companion object {
        const val PORT = 52344
        const val MAX_SECONDS = 60
        private val MAGIC = "WLSPEED1".toByteArray(Charsets.US_ASCII)

        /**
         * Run a test against [host] for [seconds]. [progress] gets (elapsed s, sender-side MB/s)
         * about once a second. Blocking: call from a background thread or Dispatchers.IO.
         */
        fun run(host: String, seconds: Int = 30, progress: ((Double, Double) -> Unit)? = null): SpeedTestResult {
            val secs = seconds.coerceIn(1, MAX_SECONDS)
            val socket = Socket()
            try {
                socket.soTimeout = 10_000
                socket.sendBufferSize = 4 * 1024 * 1024
                try {
                    socket.connect(InetSocketAddress(host, PORT), 5_000)
                } catch (e: IOException) {
                    throw SpeedTestException("Could not reach the other device's speed test. Make sure WaveLink is open and up to date on both devices.")
                }
                val out = DataOutputStream(socket.getOutputStream())
                val input = DataInputStream(socket.getInputStream())
                out.write(MAGIC)
                out.writeInt(secs)
                out.writeInt(0)
                out.flush()
                val ready = ByteArray(8)
                try {
                    input.readFully(ready)
                } catch (e: IOException) {
                    throw SpeedTestException("The other device does not support the speed test yet. Update WaveLink on it.")
                }
                if (!ready.contentEquals(MAGIC)) throw SpeedTestException("The other device does not support the speed test yet. Update WaveLink on it.")
                socket.soTimeout = 30_000

                // 1 MiB of random bytes, generated once. No disk involved.
                val payload = ByteArray(1 shl 20).also { SecureRandom().nextBytes(it) }
                val raw = socket.getOutputStream()
                val startNs = System.nanoTime()
                val endNs = startNs + secs * 1_000_000_000L
                var nextReportNs = startNs + 1_000_000_000L
                var sent = 0L
                while (System.nanoTime() < endNs) {
                    raw.write(payload)
                    sent += payload.size
                    val now = System.nanoTime()
                    if (now >= nextReportNs) {
                        val elapsed = (now - startNs) / 1e9
                        progress?.invoke(elapsed, sent / elapsed / 1e6)
                        nextReportNs += 1_000_000_000L
                    }
                }
                raw.flush()
                socket.shutdownOutput()
                val bytes = input.readLong()
                val micros = input.readLong()
                return SpeedTestResult(bytes, micros)
            } catch (e: SpeedTestException) {
                throw e
            } catch (e: IOException) {
                throw SpeedTestException("The connection dropped during the test.")
            } finally {
                try { socket.close() } catch (_: IOException) {}
            }
        }

        /** Receiver side of one test. Returns null if the peer is not a valid speed test client. */
        internal fun serve(socket: Socket): SpeedTestResult? {
            socket.soTimeout = 15_000
            socket.receiveBufferSize = 4 * 1024 * 1024
            val input = DataInputStream(socket.getInputStream())
            val out = DataOutputStream(socket.getOutputStream())
            val header = ByteArray(8)
            input.readFully(header)
            if (!header.contentEquals(MAGIC)) return null
            val seconds = input.readInt()
            input.readInt() // flags, reserved
            if (seconds < 1 || seconds > MAX_SECONDS) return null
            out.write(MAGIC)
            out.flush()

            val deadlineNs = System.nanoTime() + (seconds + 10) * 1_000_000_000L
            val buf = ByteArray(4 * 1024 * 1024)
            var total = 0L
            var firstNs = 0L
            var lastNs = 0L
            val raw = socket.getInputStream()
            while (true) {
                if (System.nanoTime() > deadlineNs) return null
                val n = raw.read(buf)
                if (n < 0) break
                if (n == 0) continue
                val now = System.nanoTime()
                if (firstNs == 0L) firstNs = now
                lastNs = now
                total += n
            }
            val micros = if (firstNs == 0L) 0L else (lastNs - firstNs) / 1000
            out.writeLong(total)
            out.writeLong(micros)
            out.flush()
            return SpeedTestResult(total, micros)
        }
    }

    private var serverSocket: ServerSocket? = null
    private val busy = AtomicBoolean(false)

    /** Start the receiver on port 52344. One test at a time. [onResult] runs on a background thread. */
    fun startReceiver(onResult: (SpeedTestResult) -> Unit) {
        if (serverSocket != null) return
        val server = try {
            ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(PORT))
            }
        } catch (e: IOException) {
            return
        }
        serverSocket = server
        Thread({
            while (!server.isClosed) {
                val conn = try { server.accept() } catch (e: IOException) { break }
                if (!busy.compareAndSet(false, true)) {
                    try { conn.close() } catch (_: IOException) {}
                    continue
                }
                Thread({
                    try {
                        serve(conn)?.let(onResult)
                    } catch (_: SocketTimeoutException) {
                    } catch (_: EOFException) {
                    } catch (_: IOException) {
                    } finally {
                        try { conn.close() } catch (_: IOException) {}
                        busy.set(false)
                    }
                }, "wavelink-speedtest-rx").start()
            }
        }, "wavelink-speedtest-accept").apply { isDaemon = true }.start()
    }

    fun stopReceiver() {
        try { serverSocket?.close() } catch (_: IOException) {}
        serverSocket = null
    }
}
