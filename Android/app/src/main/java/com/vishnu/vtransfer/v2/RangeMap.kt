package com.vishnu.vtransfer.v2

import java.util.Base64

/** Which chunks of a part file are durably on disk, plus each chunk's CRC32C. */
class RangeMap(val size: Long, val chunkSize: Int) {
    val chunks: Long = if (size == 0L) 0 else (size + chunkSize - 1) / chunkSize
    private var done = ByteArray(((chunks + 7) / 8).toInt())
    private var crcs = IntArray(chunks.toInt())

    fun chunkLen(i: Long): Long = minOf(chunkSize.toLong(), size - i * chunkSize)
    fun isDone(i: Long): Boolean = (done[(i / 8).toInt()].toInt() and (0x80 ushr (i % 8).toInt())) != 0
    fun setDone(i: Long, crc: Int) {
        val k = (i / 8).toInt()
        done[k] = (done[k].toInt() or (0x80 ushr (i % 8).toInt())).toByte()
        crcs[i.toInt()] = crc
    }
    fun clear(i: Long) {
        val k = (i / 8).toInt()
        done[k] = (done[k].toInt() and (0x80 ushr (i % 8).toInt()).inv()).toByte()
        crcs[i.toInt()] = 0
    }
    fun crc(i: Long) = crcs[i.toInt()]
    fun doneBytes(): Long { var s = 0L; for (i in 0 until chunks) if (isDone(i)) s += chunkLen(i); return s }
    fun complete(): Boolean = (0 until chunks).all { isDone(it) }

    /** Missing `[start, end)` byte ranges, merged. */
    fun missing(): List<LongArray> {
        val out = ArrayList<LongArray>()
        for (i in 0 until chunks) {
            if (isDone(i)) continue
            val s = i * chunkSize
            val e = s + chunkLen(i)
            val last = out.lastOrNull()
            if (last != null && last[1] == s) last[1] = e else out.add(longArrayOf(s, e))
        }
        return out
    }

    fun bitmapB64(): String = Base64.getEncoder().encodeToString(done)
    fun crcB64(): String {
        val b = java.nio.ByteBuffer.allocate(crcs.size * 4)
        crcs.forEach { b.putInt(it) }
        return Base64.getEncoder().encodeToString(b.array())
    }

    companion object {
        fun fromParts(size: Long, chunkSize: Int, bitmap: String, crc: String): RangeMap? {
            val m = RangeMap(size, chunkSize)
            val d = try { Base64.getDecoder().decode(bitmap) } catch (e: IllegalArgumentException) { return null }
            val c = try { Base64.getDecoder().decode(crc) } catch (e: IllegalArgumentException) { return null }
            if (d.size != m.done.size || c.size != m.crcs.size * 4) return null
            m.done = d
            val bb = java.nio.ByteBuffer.wrap(c)
            for (i in m.crcs.indices) m.crcs[i] = bb.int
            return m
        }
    }
}
