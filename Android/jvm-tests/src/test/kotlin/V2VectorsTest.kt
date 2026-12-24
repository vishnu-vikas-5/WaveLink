import com.vishnu.vtransfer.v2.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class V2VectorsTest {
    private fun load(n: String) = JSONObject(File(System.getProperty("wavelink.vectors"), n).readText())

    @Test fun crc32c() {
        val a = load("crc32c.json").getJSONArray("vectors")
        for (i in 0 until a.length()) {
            val v = a.getJSONObject(i)
            val data = if (v.has("ascii")) v.getString("ascii").toByteArray() else Wire.unhex(v.getString("hex"))
            assertEquals(v.getLong("crc32c"), Crc32c.compute(data).toLong() and 0xFFFFFFFFL)
        }
    }

    @Test fun frames() {
        val f = load("frames.json")
        val a = f.getJSONArray("vectors")
        for (i in 0 until a.length()) {
            val v = a.getJSONObject(i)
            val payload = Wire.unhex(v.getString("payloadHex"))
            val type = v.getInt("type")
            val enc = Wire.encode(type, payload)
            assertEquals(v.getString("frameHex"), Wire.hex(enc))
            assertEquals(type to payload.size, Wire.decodeHeader(enc))
            if (type == Wire.DATA) {
                val h = Wire.decodeDataHeader(payload)
                assertEquals(v.getInt("fileIndex"), h.file)
                assertEquals(v.getLong("offset"), h.offset)
                assertEquals(v.getLong("crc32c"), h.crc.toLong() and 0xFFFFFFFFL)
                val data = Wire.unhex(v.getString("dataHex"))
                assertEquals(h.crc, Crc32c.compute(data))
            }
        }
        val bad = f.getJSONArray("invalid")
        for (i in 0 until bad.length()) {
            try { Wire.decodeHeader(Wire.unhex(bad.getJSONObject(i).getString("frameHex"))); fail(bad.getJSONObject(i).getString("why")) } catch (e: ProtocolException) {}
        }
    }

    @Test fun sas() {
        val a = load("sas.json").getJSONArray("vectors")
        for (i in 0 until a.length()) {
            val v = a.getJSONObject(i)
            assertEquals(v.getString("code"), Sas.code(Wire.unhex(v.getString("a")), Wire.unhex(v.getString("b"))))
        }
    }

    @Test fun rangemap() {
        val a = load("rangemap.json").getJSONArray("vectors")
        for (i in 0 until a.length()) {
            val v = a.getJSONObject(i)
            val m = RangeMap(v.getLong("size"), v.getInt("chunkSize"))
            assertEquals(v.getLong("chunks"), m.chunks)
            val d = v.getJSONArray("done")
            for (k in 0 until d.length()) m.setDone(d.getLong(k), 7)
            assertEquals(v.getString("bitmap"), m.bitmapB64())
            val want = v.getJSONArray("missing")
            val got = m.missing()
            assertEquals(want.length(), got.size)
            for (k in got.indices) {
                assertEquals(want.getJSONArray(k).getLong(0), got[k][0])
                assertEquals(want.getJSONArray(k).getLong(1), got[k][1])
            }
            val back = RangeMap.fromParts(m.size, m.chunkSize, m.bitmapB64(), m.crcB64())!!
            assertEquals(m.missing().map { it.toList() }, back.missing().map { it.toList() })
        }
    }

    @Test fun names() {
        val a = load("names.json").getJSONArray("vectors")
        for (i in 0 until a.length()) {
            val v = a.getJSONObject(i)
            assertEquals(v.getString("input"), v.getString("output"), Names.sanitize(v.getString("input")))
        }
    }
}
