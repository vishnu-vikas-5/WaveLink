package com.vishnu.vtransfer.v2

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.File
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedTrustManager

/**
 * TLS 1.3 with mutual certificates and no CA (protocol-v2.md section 3). JSSE still verifies each
 * side's handshake signature, so the peer proves it owns the certificate it shows; trust is then
 * decided by fingerprint in [TrustStore].
 */
class TlsIdentity(val keyManagers: Array<KeyManager>, val certDer: ByteArray) {
    val fingerprint: ByteArray get() = Wire.sha256(certDer)

    private val ctx: SSLContext by lazy {
        SSLContext.getInstance("TLSv1.3").apply { init(keyManagers, arrayOf(AcceptAnyTrustManager), SecureRandom()) }
    }

    fun serverSocket(port: Int, bindAll: Boolean = true): SSLServerSocket {
        val s = ctx.serverSocketFactory.createServerSocket() as SSLServerSocket
        s.reuseAddress = true
        s.bind(if (bindAll) InetSocketAddress(port) else InetSocketAddress("127.0.0.1", port))
        s.enabledProtocols = arrayOf("TLSv1.3")
        s.needClientAuth = true
        val p = s.sslParameters
        p.applicationProtocols = arrayOf(ALPN)
        p.needClientAuth = true
        s.sslParameters = p
        return s
    }

    fun connect(host: String, port: Int, timeoutMs: Int = 5000): Conn {
        val raw = Socket()
        raw.tcpNoDelay = true
        raw.connect(InetSocketAddress(host, port), timeoutMs)
        val s = ctx.socketFactory.createSocket(raw, host, port, true) as SSLSocket
        s.enabledProtocols = arrayOf("TLSv1.3")
        val p = s.sslParameters
        p.applicationProtocols = arrayOf(ALPN)
        s.sslParameters = p
        s.soTimeout = timeoutMs * 2
        s.startHandshake()
        return Conn.wrap(s)
    }

    companion object {
        const val ALPN = "wavelink/2"
    }
}

object AcceptAnyTrustManager : X509ExtendedTrustManager() {
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) {}
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) {}
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) {}
    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

/** A framed v2 connection. Writes are synchronized so a reader thread and a writer can share it. */
class Conn private constructor(val socket: SSLSocket, val peerFp: ByteArray) {
    val input = DataInputStream(BufferedInputStream(socket.inputStream, 1 shl 20))
    private val out = BufferedOutputStream(socket.outputStream, 1 shl 20)
    val peerFpHex: String get() = Wire.hex(peerFp)

    fun send(type: Int, vararg parts: ByteArray) = synchronized(this) {
        Wire.writeFrame(out, type, *parts)
        out.flush()
    }

    /** Blocks up to [timeoutMs]; a timeout means the connection is treated as dead. */
    fun recv(timeoutMs: Int = 30_000): Wire.Frame {
        socket.soTimeout = timeoutMs
        return Wire.readFrame(input)
    }

    fun error(code: String, message: String) = try { send(Wire.ERROR, json("code" to code, "message" to message)) } catch (_: Exception) {}

    fun close() = try { socket.close() } catch (_: Exception) {}

    companion object {
        fun wrap(s: SSLSocket): Conn {
            if (s.applicationProtocol != TlsIdentity.ALPN) {
                s.close()
                throw ProtocolException("peer did not agree on wavelink/2")
            }
            val cert = s.session.peerCertificates.firstOrNull() ?: throw ProtocolException("peer sent no certificate")
            return Conn(s, Wire.sha256(cert.encoded))
        }

        /** Server side: finish the handshake of an accepted socket. */
        fun accept(s: SSLSocket): Conn {
            s.soTimeout = 10_000
            s.startHandshake()
            return wrap(s)
        }
    }
}

/** Trusted devices pinned by fingerprint (trust on first use). */
class TrustStore(private val file: File) {
    data class Device(val deviceId: String, val deviceName: String, val fingerprint: String)
    enum class State { TRUSTED, UNKNOWN, IDENTITY_CHANGED }

    private val devices = ArrayList<Device>()

    init {
        try {
            val a = org.json.JSONArray(file.readText())
            for (i in 0 until a.length()) {
                val o = a.getJSONObject(i)
                devices += Device(o.getString("deviceId"), o.getString("deviceName"), o.getString("fingerprint"))
            }
        } catch (_: Exception) {}
    }

    @Synchronized fun check(deviceId: String, fpHex: String): State = when {
        devices.any { it.fingerprint == fpHex } -> State.TRUSTED
        devices.any { it.deviceId == deviceId } -> State.IDENTITY_CHANGED
        else -> State.UNKNOWN
    }

    @Synchronized fun add(d: Device) {
        devices.removeAll { it.fingerprint == d.fingerprint }
        devices += d
        save()
    }

    @Synchronized fun remove(fpHex: String) { devices.removeAll { it.fingerprint == fpHex }; save() }

    @Synchronized fun list(): List<Device> = devices.toList()

    private fun save() {
        val a = org.json.JSONArray()
        devices.forEach { a.put(org.json.JSONObject().put("deviceId", it.deviceId).put("deviceName", it.deviceName).put("fingerprint", it.fingerprint)) }
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.writeText(a.toString())
        tmp.renameTo(file)
    }
}

/** Unused-server helper so callers can bind on any free port in tests. */
fun freePort(): Int = ServerSocket(0).use { it.localPort }
