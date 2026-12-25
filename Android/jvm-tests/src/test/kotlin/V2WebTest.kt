import com.vishnu.vtransfer.v2.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.net.Socket
import java.security.MessageDigest

/** The Android browser-page server, same scenarios as Windows/core/tests/web.rs. */
class V2WebTest {
    class Resp(val code: Int, val headers: String, val body: ByteArray) { val json get() = try { JSONObject(String(body)) } catch (e: Exception) { JSONObject() } }

    private fun http(port: Int, method: String, path: String, headers: Map<String, String> = emptyMap(), body: ByteArray = ByteArray(0)): Resp {
        Socket("127.0.0.1", port).use { s ->
            val sb = StringBuilder("$method $path HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: ${body.size}\r\n")
            headers.forEach { (k, v) -> sb.append("$k: $v\r\n") }
            sb.append("\r\n")
            s.getOutputStream().write(sb.toString().toByteArray()); s.getOutputStream().write(body); s.getOutputStream().flush()
            val all = s.getInputStream().readBytes()
            var split = 0
            while (!(all[split] == '\r'.code.toByte() && all[split + 1] == '\n'.code.toByte() && all[split + 2] == '\r'.code.toByte() && all[split + 3] == '\n'.code.toByte())) split++
            val head = String(all, 0, split)
            return Resp(head.substring(9, 12).toInt(), head, all.copyOfRange(split + 4, all.size))
        }
    }

    private fun server(dir: File, allow: Boolean): Pair<WebServer, Int> {
        val page = File(System.getProperty("wavelink.webpage"))
        val srv = WebServer("Test Phone", dir, object : WebHooks { override fun approveBrowser(what: String) = allow }, { File(page, it).readBytes() })
        return srv to srv.start(0, bindAll = false)
    }

    private fun session(srv: WebServer, port: Int): String {
        val token = srv.newToken("127.0.0.1").substringAfter("t=")
        val r = http(port, "POST", "/api/session", mapOf("User-Agent" to "iPhone Safari"), JSONObject().put("token", token).toString().toByteArray())
        assertEquals(200, r.code)
        assertEquals(403, http(port, "POST", "/api/session", body = JSONObject().put("token", token).toString().toByteArray()).code)
        val req = r.json.getString("request")
        repeat(100) {
            val p = http(port, "GET", "/api/session/$req").json
            if (p.getString("state") == "approved") return p.getString("session")
            if (p.getString("state") == "denied") return ""
            Thread.sleep(20)
        }
        fail("no answer"); return ""
    }

    @Test fun approvalAndPage() {
        val (srv, port) = server(tmp(), true)
        assertEquals(200, http(port, "GET", "/").code)
        assertEquals(401, http(port, "GET", "/api/files").code)
        val s = session(srv, port)
        assertEquals(200, http(port, "GET", "/api/files", mapOf("X-WaveLink-Session" to s)).code)
        srv.stopSharing()
        assertEquals(401, http(port, "GET", "/api/files", mapOf("X-WaveLink-Session" to s)).code)
        val (srv2, port2) = server(tmp(), false)
        assertEquals("", session(srv2, port2))
    }

    @Test fun rangedDownloads() {
        val dir = tmp()
        val f = File(dir, "clip.bin"); val data = ByteArray(300_000) { (it % 251).toByte() }; f.writeBytes(data)
        val (srv, port) = server(File(dir, "in"), true)
        srv.share(listOf(f))
        val s = session(srv, port)
        val id = http(port, "GET", "/api/files", mapOf("X-WaveLink-Session" to s)).json.getJSONArray("files").getJSONObject(0).getString("id")
        val path = "/d/$id/clip.bin?s=$s"
        val full = http(port, "GET", path)
        assertEquals(200, full.code); assertArrayEquals(data, full.body)
        assertTrue(full.headers.contains("Accept-Ranges: bytes")); assertTrue(full.headers.contains("Content-Disposition: attachment"))
        val r = http(port, "GET", path, mapOf("Range" to "bytes=100-199"))
        assertEquals(206, r.code); assertArrayEquals(data.copyOfRange(100, 200), r.body)
        assertTrue(r.headers.contains("Content-Range: bytes 100-199/300000"))
        assertArrayEquals(data.copyOfRange(299_995, 300_000), http(port, "GET", path, mapOf("Range" to "bytes=-5")).body)
        assertEquals(416, http(port, "GET", path, mapOf("Range" to "bytes=300000-")).code)
    }

    @Test fun uploadsResumeAndVerify() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        val data = ByteArray(5_000_000) { ((it * 2654435761L) ushr 24).toByte() }
        val meta = JSONObject().put("name", "../clip.mov").put("size", data.size).put("lastModified", 1234).toString().toByteArray()
        val h = mapOf("X-WaveLink-Session" to s)
        val id = http(port, "POST", "/api/upload", h, meta).json.getString("id")
        val p = 2_000_000
        val piece = data.copyOfRange(0, p)
        val crc = Crc32c.compute(piece).toLong() and 0xFFFFFFFFL
        assertEquals(422, http(port, "PUT", "/api/upload/$id?offset=0", h + ("X-Chunk-CRC32C" to (crc xor 1).toString()), piece).code)
        assertEquals(200, http(port, "PUT", "/api/upload/$id?offset=0", h + ("X-Chunk-CRC32C" to crc.toString()), piece).code)
        assertEquals(409, http(port, "PUT", "/api/upload/$id?offset=0", h + ("X-Chunk-CRC32C" to crc.toString()), piece).code)
        // App restart: a new server on the same folder resumes from the saved progress.
        srv.stop()
        val (srv2, port2) = server(dir, true)
        val s2 = session(srv2, port2)
        val h2 = mapOf("X-WaveLink-Session" to s2)
        assertEquals(p, http(port2, "POST", "/api/upload", h2, meta).json.getInt("received"))
        val rest = data.copyOfRange(p, data.size)
        assertEquals(200, http(port2, "PUT", "/api/upload/$id?offset=$p", h2 + ("X-Chunk-CRC32C" to (Crc32c.compute(rest).toLong() and 0xFFFFFFFFL).toString()), rest).code)
        val sha = Wire.hex(MessageDigest.getInstance("SHA-256").digest(data))
        assertTrue(http(port2, "POST", "/api/upload/$id/finish", h2, JSONObject().put("sha256", sha).toString().toByteArray()).json.getBoolean("ok"))
        assertArrayEquals(data, File(dir, "clip.mov").readBytes())
        assertEquals(listOf("clip.mov"), dir.list()!!.toList())
    }

    @Test fun cancelDeletesThePartialUpload() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        val h = mapOf("X-WaveLink-Session" to s)
        val meta = JSONObject().put("name", "clip.mov").put("size", 3_000_000).put("lastModified", 9).toString().toByteArray()
        val id = http(port, "POST", "/api/upload", h, meta).json.getString("id")
        val piece = ByteArray(1_000_000) { 7 }
        val crc = Crc32c.compute(piece).toLong() and 0xFFFFFFFFL
        assertEquals(200, http(port, "PUT", "/api/upload/$id?offset=0", h + ("X-Chunk-CRC32C" to crc.toString()), piece).code)
        assertTrue((dir.listFiles()?.size ?: 0) > 0)
        assertEquals(200, http(port, "DELETE", "/api/upload/$id", h).code)
        assertEquals(404, http(port, "GET", "/api/upload/$id", h).code)
        assertEquals(0, dir.listFiles()?.size ?: 0)
        assertEquals(0, http(port, "POST", "/api/upload", h, meta).json.getInt("received"))
    }

    @Test fun appCancelStopsThePageAndDeletesThePartialUpload() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        val h = mapOf("X-WaveLink-Session" to s)
        val meta = JSONObject().put("name", "movie.mkv").put("size", 3_000_000).put("lastModified", 5).toString().toByteArray()
        val id = http(port, "POST", "/api/upload", h, meta).json.getString("id")
        val piece = ByteArray(1_000_000) { 7 }
        val crc = Crc32c.compute(piece).toLong() and 0xFFFFFFFFL
        val hc = h + ("X-Chunk-CRC32C" to crc.toString())
        assertEquals(200, http(port, "PUT", "/api/upload/$id?offset=0", hc, piece).code)
        assertTrue(srv.cancelUpload("movie.mkv"))
        assertEquals(0, dir.listFiles()?.size ?: 0)
        assertEquals(410, http(port, "PUT", "/api/upload/$id?offset=1000000", hc, piece).code)
        assertEquals(410, http(port, "POST", "/api/upload", h, meta).code)
    }

    private fun crcOf(b: ByteArray) = (Crc32c.compute(b).toLong() and 0xFFFFFFFFL).toString()

    @Test fun piecesSentAtOnceAreWrittenInOrder() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        val h = mapOf("X-WaveLink-Session" to s)
        val data = ByteArray(3_000_000) { ((it * 2246822519L) ushr 23).toByte() }
        val meta = JSONObject().put("name", "par.bin").put("size", data.size).put("lastModified", 7).toString().toByteArray()
        val st = http(port, "POST", "/api/upload", h, meta).json
        assertEquals(3, st.getInt("parallel"))
        val id = st.getString("id")
        val p = 1_000_000
        val codes = IntArray(3)
        // Last piece first, then the middle one, then the first.
        val threads = listOf(2 to 0L, 1 to 150L, 0 to 300L).map { (k, delay) ->
            Thread {
                Thread.sleep(delay)
                val piece = data.copyOfRange(k * p, (k + 1) * p)
                codes[k] = http(port, "PUT", "/api/upload/$id?offset=${k * p}", h + ("X-Chunk-CRC32C" to crcOf(piece)), piece).code
            }.also { it.start() }
        }
        threads.forEach { it.join() }
        assertArrayEquals(intArrayOf(200, 200, 200), codes)
        val sha = Wire.hex(MessageDigest.getInstance("SHA-256").digest(data))
        assertTrue(http(port, "POST", "/api/upload/$id/finish", h, JSONObject().put("sha256", sha).toString().toByteArray()).json.getBoolean("ok"))
        assertArrayEquals(data, File(dir, "par.bin").readBytes())
    }

    @Test fun aWaitingPieceGivesUpWhenThePageRestartsTheUpload() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        val h = mapOf("X-WaveLink-Session" to s)
        val meta = JSONObject().put("name", "gen.bin").put("size", 2_000_000).put("lastModified", 9).toString().toByteArray()
        val id = http(port, "POST", "/api/upload", h, meta).json.getString("id")
        val piece = ByteArray(1_000_000) { 5 }
        var code = 0
        val early = Thread { code = http(port, "PUT", "/api/upload/$id?offset=1000000", h + ("X-Chunk-CRC32C" to crcOf(piece)), piece).code }.also { it.start() }
        Thread.sleep(200)
        assertEquals(0, http(port, "POST", "/api/upload", h, meta).json.getInt("received"))
        early.join()
        assertEquals(409, code)
        assertEquals(409, http(port, "PUT", "/api/upload/$id?offset=${1L shl 30}", h + ("X-Chunk-CRC32C" to crcOf(byteArrayOf(1))), byteArrayOf(1)).code)
    }

    @Test fun speedCheckReadsAndKeepsNothing() {
        val dir = tmp()
        val (srv, port) = server(dir, true)
        val s = session(srv, port)
        assertEquals(401, http(port, "POST", "/api/speed", body = ByteArray(1000)).code)
        val r = http(port, "POST", "/api/speed", mapOf("X-WaveLink-Session" to s), ByteArray(4_000_000))
        assertEquals(200, r.code)
        assertEquals(4_000_000, r.json.getInt("received"))
        assertEquals(0, dir.listFiles()?.size ?: 0)
    }

    @Test fun servesTheWaveLinkIcon() {
        val (_, port) = server(tmp(), true)
        val r = http(port, "GET", "/apple-touch-icon.png")
        assertEquals(200, r.code)
        assertTrue(r.headers.contains("image/png", ignoreCase = true))
        assertTrue(r.body.size > 1000 && r.body[1] == 'P'.code.toByte())
    }
}
