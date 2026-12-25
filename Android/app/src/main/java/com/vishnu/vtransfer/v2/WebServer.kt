package com.vishnu.vtransfer.v2

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap

/** What the app shows or decides for the browser page. Called from server threads. */
interface WebHooks {
    /** Blocking: may this browser connect? [what] is like "iPhone (Safari)". */
    fun approveBrowser(what: String): Boolean
    fun onUploadProgress(name: String, received: Long, total: Long) {}
    fun onUploadSaved(file: File) {}
    fun onProblem(message: String) {}
}

/**
 * Browser page server on port 52345 (see /protocol/web-page.md). Plain HTTP: the page is NOT
 * encrypted on the Wi-Fi and says so. Same behaviour as the Rust reference (Windows/core/src/web.rs).
 */
class WebServer(
    private val deviceName: String,
    private val dir: File,
    private val hooks: WebHooks,
    /** Returns the bytes of "index.html", "hash.js" or "icon.png". */
    private val asset: (String) -> ByteArray?,
    private val preallocator: Preallocator = SetLengthPreallocator
) {
    companion object {
        const val PORT = 52345
        private const val TOKEN_TTL = 10 * 60 * 1000L
        private const val SESSION_TTL = 12 * 3600 * 1000L
        private const val MAX_PIECE = 32 * 1024 * 1024 + 1024
        /** The page may send this many pieces at once on separate connections; they are written in order. */
        const val PARALLEL = 3
        private const val PIECE = 16L shl 20
        private const val AHEAD_LIMIT = (PARALLEL + 1) * 2 * PIECE
        private const val WAIT_FOR_TURN_MS = 120_000L
        private val rnd = SecureRandom()
        fun randHex(): String = Wire.hex(ByteArray(16).also { rnd.nextBytes(it) })
    }

    /** A file offered to the browser. [open] gives a fresh positional-read channel. */
    class SharedFile(val id: String, val name: String, val size: Long, val open: () -> java.nio.channels.FileChannel)

    private class Upload(val name: String, val size: Long, var received: Long, val part: File, val meta: File, val raf: RandomAccessFile, var hasher: MessageDigest?) {
        /** Set by a cancel; a piece still waiting for the lock then stops. */
        var cancelled = false
        /** Goes up each time the page (re)starts the upload, so pieces left waiting from a dropped attempt give up. */
        var generation = 0L
    }

    private val files = java.util.concurrent.CopyOnWriteArrayList<SharedFile>()
    private val tokens = ConcurrentHashMap<String, Long>()
    private val requests = ConcurrentHashMap<String, String>() // "pending" | "denied" | session
    private val sessions = ConcurrentHashMap<String, Long>()
    private val uploads = ConcurrentHashMap<String, Upload>()
    /** Uploads stopped from this app's Cancel button, so the page's retries get 410 and stop. */
    private val cancelled = ConcurrentHashMap<String, Long>()
    private val gone = JSONObject().put("message", "Cancelled on the other device.").toString()

    private fun wasCancelled(id: String): Boolean {
        val now = System.currentTimeMillis()
        cancelled.entries.removeIf { now - it.value > 180_000 }
        return cancelled.containsKey(id)
    }

    private fun discard(u: Upload) = synchronized(u) {
        u.cancelled = true
        (u as Object).notifyAll()
        try { u.raf.close() } catch (_: Exception) {}
        u.part.delete(); u.meta.delete()
    }

    /** Cancel button in the app: stop the browser upload with this file name and delete what arrived. */
    fun cancelUpload(name: String): Boolean {
        var any = false
        for ((id, u) in uploads.entries.toList()) {
            if (u.name != name) continue
            if (uploads.remove(id) != null) { cancelled[id] = System.currentTimeMillis(); discard(u); any = true }
        }
        return any
    }
    @Volatile private var server: ServerSocket? = null

    fun start(port: Int = PORT, bindAll: Boolean = true): Int {
        dir.mkdirs()
        val s = ServerSocket()
        s.reuseAddress = true
        s.bind(if (bindAll) InetSocketAddress(port) else InetSocketAddress("127.0.0.1", port))
        server = s
        Thread({
            while (!s.isClosed) {
                val c = try { s.accept() } catch (e: IOException) { break }
                Thread({ try { connection(c) } catch (_: Exception) {} finally { gracefulClose(c) } }, "wl-web").start()
            }
        }, "wl-web-accept").apply { isDaemon = true }.start()
        return s.localPort
    }

    fun stop() { try { server?.close() } catch (_: IOException) {} }

    /**
     * Send FIN, then read until the browser closes (or 2 s pass). Closing with unread input makes
     * the system send a reset, which can throw away the response the browser has not read yet.
     */
    private fun gracefulClose(c: Socket) {
        try {
            c.shutdownOutput()
            c.soTimeout = 2000
            val b = ByteArray(16 * 1024)
            var left = 4 * 1024 * 1024
            val i = c.getInputStream()
            while (left > 0) { val n = i.read(b); if (n < 0) break; left -= n }
        } catch (_: Exception) {
        } finally {
            try { c.close() } catch (_: Exception) {}
        }
    }

    fun newToken(lanIp: String): String {
        val now = System.currentTimeMillis()
        tokens.entries.removeIf { now - it.value > TOKEN_TTL }
        val t = randHex()
        tokens[t] = now
        return "http://$lanIp:$PORT/?t=$t"
    }

    fun share(list: List<File>) { list.filter { it.isFile }.forEach { f -> shareSource(f.name, f.length()) { RandomAccessFile(f, "r").channel } } }
    /** Shares anything that can be opened as a channel (Android content URIs). */
    fun shareSource(name: String, size: Long, open: () -> java.nio.channels.FileChannel) {
        files += SharedFile(randHex().take(16), Names.sanitize(name), size, open)
    }
    fun shared(): List<SharedFile> = files.toList()
    fun stopSharing() { files.clear(); tokens.clear(); sessions.clear(); requests.clear() }

    private fun validSession(s: String?): Boolean {
        val now = System.currentTimeMillis()
        sessions.entries.removeIf { now - it.value > SESSION_TTL }
        return !s.isNullOrEmpty() && sessions.containsKey(s)
    }

    private class Req(val method: String, val path: String, val query: Map<String, String>, val headers: Map<String, String>) {
        fun h(n: String) = headers[n] ?: ""
    }

    private fun readLine(i: InputStream, limit: IntArray): String? {
        val sb = StringBuilder()
        while (true) {
            val b = i.read()
            if (b < 0) return if (sb.isEmpty()) null else sb.toString()
            if (--limit[0] < 0) throw IOException("headers too large")
            if (b == '\n'.code) return sb.toString().trimEnd('\r')
            sb.append(b.toChar())
        }
    }

    private fun decode(s: String) = try { java.net.URLDecoder.decode(s.replace("+", "%2B"), "UTF-8") } catch (e: Exception) { s }

    private fun readRequest(i: InputStream): Req? {
        val limit = intArrayOf(16 * 1024)
        val line = readLine(i, limit) ?: return null
        val parts = line.split(" ")
        if (parts.size < 2) return null
        val target = parts[1]
        val q = target.indexOf('?')
        val path = decode(if (q >= 0) target.substring(0, q) else target)
        val query = if (q >= 0) target.substring(q + 1).split("&").mapNotNull { kv ->
            val e = kv.indexOf('='); if (e < 0) null else kv.substring(0, e) to decode(kv.substring(e + 1))
        }.toMap() else emptyMap()
        val headers = HashMap<String, String>()
        while (true) {
            val h = readLine(i, limit) ?: return null
            if (h.isEmpty()) break
            val c = h.indexOf(':')
            if (c > 0) headers[h.substring(0, c).trim().lowercase()] = h.substring(c + 1).trim()
        }
        return Req(parts[0], path, query, headers)
    }

    private fun connection(sock: Socket) {
        sock.soTimeout = 60_000
        val input = BufferedInputStream(sock.getInputStream(), 256 * 1024)
        val out = sock.getOutputStream()
        while (true) {
            val req = readRequest(input) ?: return
            route(req, input, out)
            if (req.h("connection").equals("close", ignoreCase = true)) return
        }
    }

    private fun readBody(i: InputStream, len: Int): ByteArray {
        val b = ByteArray(len)
        var got = 0
        while (got < len) { val n = i.read(b, got, len - got); if (n < 0) throw IOException("body ended early"); got += n }
        return b
    }

    private fun drain(i: InputStream, len: Long) { var left = len; val b = ByteArray(65536); while (left > 0) { val n = i.read(b, 0, minOf(left, 65536L).toInt()); if (n < 0) return; left -= n } }

    private fun route(req: Req, i: InputStream, o: OutputStream) {
        val len = req.h("content-length").toLongOrNull() ?: 0L
        val session = req.h("x-wavelink-session").ifEmpty { req.query["s"] ?: "" }
        fun small(): JSONObject = if (len > 64 * 1024) JSONObject() else try { JSONObject(String(readBody(i, len.toInt()), Charsets.UTF_8)) } catch (e: Exception) { JSONObject() }
        val p = req.path
        when {
            req.method == "GET" && (p == "/" || p == "/index.html") -> respond(o, 200, "text/html; charset=utf-8", asset("index.html") ?: ByteArray(0))
            req.method == "GET" && p == "/hash.js" -> respond(o, 200, "text/javascript; charset=utf-8", asset("hash.js") ?: ByteArray(0))
            req.method == "GET" && p in setOf("/icon.png", "/apple-touch-icon.png", "/apple-touch-icon-precomposed.png", "/favicon.ico") -> {
                drain(i, len); respond(o, 200, "image/png", asset("icon.png") ?: ByteArray(0))
            }
            req.method == "POST" && p == "/api/session" -> {
                val token = small().optString("token")
                val at = tokens.remove(token)
                if (at == null || System.currentTimeMillis() - at > TOKEN_TTL) {
                    json(o, 403, JSONObject().put("message", "This QR code has expired or was already used. Show a new one in WaveLink.")); return
                }
                val id = randHex()
                requests[id] = "pending"
                val what = describeAgent(req.h("user-agent"))
                Thread {
                    requests[id] = if (hooks.approveBrowser(what)) randHex().also { sessions[it] = System.currentTimeMillis() } else "denied"
                }.start()
                json(o, 200, JSONObject().put("request", id))
            }
            req.method == "GET" && p.startsWith("/api/session/") -> {
                val st = requests[p.removePrefix("/api/session/")]
                json(o, 200, when (st) {
                    null -> JSONObject().put("state", "unknown")
                    "pending", "denied" -> JSONObject().put("state", st)
                    else -> JSONObject().put("state", "approved").put("session", st)
                })
            }
            !validSession(session) -> { drain(i, len); json(o, 401, JSONObject().put("message", "Not connected. Scan the QR code in WaveLink again.")) }
            req.method == "GET" && p == "/api/files" -> json(o, 200, JSONObject().put("deviceName", deviceName).put("files",
                JSONArray().apply { files.forEach { put(JSONObject().put("id", it.id).put("name", it.name).put("size", it.size)) } }))
            req.method == "GET" && p.startsWith("/d/") -> {
                val id = p.removePrefix("/d/").substringBefore('/')
                val f = files.firstOrNull { it.id == id }
                if (f == null) json(o, 404, JSONObject().put("message", "That file is no longer shared.")) else sendFile(o, f, req.h("range"))
            }
            req.method == "POST" && p == "/api/speed" -> {
                // Speed check from the page: read the body and throw it away. Nothing is saved.
                if (len > MAX_PIECE) { drain(i, len); json(o, 400, JSONObject().put("message", "too large")); return }
                drain(i, len)
                json(o, 200, JSONObject().put("ok", true).put("received", len))
            }
            req.method == "POST" && p == "/api/upload" -> uploadStart(o, small())
            req.method == "PUT" && p.startsWith("/api/upload/") -> {
                if (len <= 0 || len > MAX_PIECE) { drain(i, len); json(o, 400, JSONObject().put("message", "piece size must be 1 byte to 32 MiB")); return }
                val body = readBody(i, len.toInt())
                uploadPiece(o, p.removePrefix("/api/upload/"), req.query["offset"]?.toLongOrNull() ?: -1, req.h("x-chunk-crc32c").toLongOrNull(), body)
            }
            req.method == "GET" && p.startsWith("/api/upload/") -> {
                val u = uploads[p.removePrefix("/api/upload/")]
                if (u == null) json(o, 404, JSONObject().put("message", "unknown upload")) else json(o, 200, JSONObject().put("received", u.received))
            }
            req.method == "DELETE" && p.startsWith("/api/upload/") -> {
                // Cancel from the browser: forget the upload and delete what arrived so far.
                drain(i, len)
                uploads.remove(p.removePrefix("/api/upload/"))?.let { discard(it) }
                json(o, 200, JSONObject().put("ok", true))
            }
            req.method == "POST" && p.startsWith("/api/upload/") && p.endsWith("/finish") ->
                uploadFinish(o, p.removePrefix("/api/upload/").removeSuffix("/finish"), small().optString("sha256"))
            else -> { drain(i, len); json(o, 404, JSONObject().put("message", "not found")) }
        }
    }

    private fun uploadStart(o: OutputStream, b: JSONObject) {
        val name = Names.sanitize(b.optString("name", "file"))
        if (!b.has("size")) { json(o, 400, JSONObject().put("message", "missing size")); return }
        val size = b.getLong("size")
        val lm = b.optLong("lastModified", 0)
        val id = Wire.hex(Wire.sha256("$name|$size|$lm".toByteArray(Charsets.UTF_8)).copyOf(16))
        if (wasCancelled(id)) { json(o, 410, JSONObject(gone)); return }
        uploads[id]?.let {
            val got = synchronized(it) { it.generation++; (it as Object).notifyAll(); it.received }
            json(o, 200, JSONObject().put("id", id).put("received", got).put("pieceSize", PIECE).put("parallel", PARALLEL)); return
        }
        val part = File(dir, "$name.${id.take(8)}.wlup")
        val meta = File(dir, "$name.${id.take(8)}.wlup.json")
        var received = 0L
        try {
            val m = JSONObject(meta.readText())
            if (m.getLong("size") == size && part.length() == size) received = minOf(m.getLong("received"), size)
        } catch (_: Exception) {}
        val raf = RandomAccessFile(part, "rw")
        if (received == 0L) {
            val needed = size + Space.margin(dir)
            val free = Space.free(dir)
            if (free < needed) {
                raf.close(); part.delete()
                val msg = NoSpaceException(needed, free).message!!
                hooks.onProblem(msg)
                json(o, 507, JSONObject().put("message", msg)); return
            }
            try { raf.setLength(0); if (size > 0) preallocator.allocate(raf, size); raf.setLength(size) } catch (e: IOException) {
                raf.close(); part.delete()
                json(o, 507, JSONObject().put("message", NoSpaceException(size, Space.free(dir)).message)); return
            }
        }
        val u = Upload(name, size, received, part, meta, raf, if (received == 0L) MessageDigest.getInstance("SHA-256") else null)
        saveMeta(u)
        uploads[id] = u
        json(o, 200, JSONObject().put("id", id).put("received", received).put("pieceSize", PIECE).put("parallel", PARALLEL))
    }

    private fun saveMeta(u: Upload) {
        val tmp = File(u.meta.path + ".tmp")
        tmp.writeText(JSONObject().put("name", u.name).put("size", u.size).put("received", u.received).toString())
        tmp.renameTo(u.meta)
    }

    private fun uploadPiece(o: OutputStream, id: String, offset: Long, crc: Long?, body: ByteArray) {
        val u = uploads[id] ?: run {
            if (wasCancelled(id)) json(o, 410, JSONObject(gone)) else json(o, 404, JSONObject().put("message", "unknown upload; start again"))
            return
        }
        synchronized(u) {
            // Wait for the pieces before this one, which are still arriving on other connections.
            val generation = u.generation
            val deadline = System.currentTimeMillis() + WAIT_FOR_TURN_MS
            while (true) {
                if (u.cancelled) { json(o, 410, JSONObject(gone)); return }
                if (offset < 0 || offset + body.size > u.size) { json(o, 409, JSONObject().put("received", u.received)); return }
                if (offset == u.received) break
                val left = deadline - System.currentTimeMillis()
                if (offset < u.received || offset - u.received > AHEAD_LIMIT || u.generation != generation || left <= 0) {
                    json(o, 409, JSONObject().put("received", u.received)); return
                }
                (u as Object).wait(minOf(left, 500L))
            }
            if (crc != (Crc32c.compute(body).toLong() and 0xFFFFFFFFL)) {
                json(o, 422, JSONObject().put("message", "piece damaged in transit; send it again").put("received", u.received)); return
            }
            try {
                val ch = u.raf.channel
                val bb = ByteBuffer.wrap(body)
                var pos = offset
                while (bb.hasRemaining()) pos += ch.write(bb, pos)
                ch.force(false)
            } catch (e: IOException) {
                json(o, 507, JSONObject().put("message", "Could not write the file (the device may be out of space).")); return
            }
            u.hasher?.update(body)
            u.received += body.size
            saveMeta(u)
            (u as Object).notifyAll()
            hooks.onUploadProgress(u.name, u.received, u.size)
            json(o, 200, JSONObject().put("received", u.received))
        }
    }

    private fun uploadFinish(o: OutputStream, id: String, sha: String) {
        val u = uploads[id] ?: run {
            if (wasCancelled(id)) json(o, 410, JSONObject(gone).put("ok", false)) else json(o, 404, JSONObject().put("ok", false).put("message", "unknown upload"))
            return
        }
        synchronized(u) {
            if (u.cancelled) { json(o, 410, JSONObject(gone).put("ok", false)); return }
            if (u.received != u.size) { json(o, 409, JSONObject().put("ok", false).put("received", u.received)); return }
            val got = u.hasher?.let { Wire.hex(it.digest()) } ?: hashFile(u.raf, u.size)
            uploads.remove(id)
            u.raf.channel.force(true)
            u.raf.close()
            if (!got.equals(sha, ignoreCase = true)) {
                u.part.delete(); u.meta.delete()
                hooks.onProblem("A file from the browser did not arrive intact and was deleted. Send it again.")
                json(o, 200, JSONObject().put("ok", false).put("message", "The file did not arrive intact. Send it again.")); return
            }
            val target = PartFile.uniqueTarget(dir, u.name)
            if (!u.part.renameTo(target)) { json(o, 500, JSONObject().put("ok", false)); return }
            u.meta.delete()
            hooks.onUploadSaved(target)
            json(o, 200, JSONObject().put("ok", true))
        }
    }

    private fun hashFile(raf: RandomAccessFile, size: Long): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(4 shl 20)
        var off = 0L
        while (off < size) {
            val n = minOf(size - off, buf.size.toLong()).toInt()
            val bb = ByteBuffer.wrap(buf, 0, n)
            var p = off
            while (bb.hasRemaining()) { val r = raf.channel.read(bb, p); if (r < 0) throw IOException("short"); p += r }
            md.update(buf, 0, n); off += n
        }
        return Wire.hex(md.digest())
    }

    /** Single `bytes=` range; null = whole file, (-1,-1) = unsatisfiable. */
    fun parseRange(h: String, size: Long): Pair<Long, Long>? {
        val spec = h.trim().removePrefix("bytes=").takeIf { h.trim().startsWith("bytes=") } ?: return null
        if (spec.contains(',')) return null
        val dash = spec.indexOf('-'); if (dash < 0) return null
        val a = spec.substring(0, dash).trim(); val b = spec.substring(dash + 1).trim()
        return if (a.isEmpty()) {
            val n = b.toLongOrNull() ?: return null
            if (n == 0L || size == 0L) -1L to -1L else (size - minOf(n, size)) to (size - 1)
        } else {
            val s = a.toLongOrNull() ?: return null
            val e = if (b.isEmpty()) size - 1 else minOf(b.toLongOrNull() ?: return null, size - 1)
            if (s >= size || s > e) -1L to -1L else s to e
        }
    }

    private fun sendFile(o: OutputStream, f: SharedFile, range: String) {
        val ch = try { f.open() } catch (e: Exception) { json(o, 404, JSONObject().put("message", "That file is gone.")); return }
        ch.use {
            val size = f.size
            val r = if (range.isEmpty()) null else parseRange(range, size)
            if (r != null && r.first < 0) {
                o.write("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */$size\r\nContent-Length: 0\r\n\r\n".toByteArray()); o.flush(); return
            }
            val (start, end) = r ?: (0L to size - 1)
            val len = if (size == 0L) 0L else end - start + 1
            val enc = f.name.toByteArray(Charsets.UTF_8).joinToString("") { b ->
                val c = b.toInt() and 0xFF
                if ((c in 0x30..0x39) || (c in 0x41..0x5A) || (c in 0x61..0x7A) || c == '-'.code || c == '.'.code || c == '_'.code || c == '~'.code) c.toChar().toString() else "%%%02X".format(c)
            }
            val code = if (r != null) 206 else 200
            val sb = StringBuilder("HTTP/1.1 $code ${if (code == 206) "Partial Content" else "OK"}\r\n")
                .append("Content-Type: application/octet-stream\r\n")
                .append("Content-Disposition: attachment; filename=\"${f.name.replace(Regex("[\"\\\\\r\n]"), "_")}\"; filename*=UTF-8''$enc\r\n")
                .append("Accept-Ranges: bytes\r\nETag: \"${size.toString(16)}-${f.id}\"\r\nContent-Length: $len\r\nCache-Control: no-store\r\n")
            if (code == 206) sb.append("Content-Range: bytes $start-$end/$size\r\n")
            sb.append("\r\n")
            o.write(sb.toString().toByteArray(Charsets.UTF_8))
            val buf = ByteBuffer.allocate(1 shl 20)
            var off = start
            var left = len
            while (left > 0) {
                buf.clear(); buf.limit(minOf(left, buf.capacity().toLong()).toInt())
                val n = ch.read(buf, off)
                if (n <= 0) throw IOException("file shrank")
                o.write(buf.array(), 0, n)
                off += n; left -= n
            }
            o.flush()
        }
    }

    private fun describeAgent(ua: String): String {
        val dev = when { "iPhone" in ua -> "iPhone"; "iPad" in ua -> "iPad"; "Android" in ua -> "Android phone"; else -> "computer" }
        val br = when { "CriOS" in ua || "Chrome" in ua -> "Chrome"; "Firefox" in ua || "FxiOS" in ua -> "Firefox"; "Safari" in ua -> "Safari"; else -> "browser" }
        return "$dev ($br)"
    }

    private fun statusText(c: Int) = when (c) { 200 -> "OK"; 400 -> "Bad Request"; 401 -> "Unauthorized"; 403 -> "Forbidden"; 404 -> "Not Found"
        409 -> "Conflict"; 410 -> "Gone"; 422 -> "Unprocessable Entity"; 507 -> "Insufficient Storage"; else -> "Error" }

    private fun respond(o: OutputStream, code: Int, type: String, body: ByteArray) {
        o.write(("HTTP/1.1 $code ${statusText(code)}\r\nContent-Type: $type\r\nContent-Length: ${body.size}\r\n" +
            "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n").toByteArray())
        o.write(body); o.flush()
    }

    private fun json(o: OutputStream, code: Int, v: JSONObject) = respond(o, code, "application/json", v.toString().toByteArray(Charsets.UTF_8))
}
