package com.vishnu.vtransfer.v2

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.security.MessageDigest

class NoSpaceException(val needed: Long, val free: Long) : IOException(
    "Not enough free space. This transfer needs %.1f GB (including a safety margin) and %.1f GB is free. Free up space and send again."
        .format(java.util.Locale.US, needed / 1e9, free / 1e9)
)

/** Reserves disk space up front. Android uses Os.posix_fallocate; plain JVM can only setLength. */
fun interface Preallocator {
    fun allocate(raf: RandomAccessFile, size: Long)
}

val SetLengthPreallocator = Preallocator { raf, size -> raf.setLength(size) }

object Space {
    fun free(dir: File): Long = dir.usableSpace
    /** max(512 MiB, 2% of the volume). */
    fun margin(dir: File): Long = maxOf(512L * 1024 * 1024, dir.totalSpace / 50)
}

private fun isNoSpace(e: IOException): Boolean {
    val m = e.message ?: return false
    return m.contains("ENOSPC") || m.contains("No space left", ignoreCase = true)
}

/**
 * Receiver-side part file: `<name>.<tid8>.wlpart` plus its range map `….wlpart.map`.
 * A chunk counts as durable only after [flush] (fsync data, then atomically rewrite the map).
 */
class PartFile private constructor(
    val dir: File,
    val finalName: String,
    val partFile: File,
    val mapFile: File,
    val transferId: String,
    val peer: String,
    val modified: Long,
    private val raf: RandomAccessFile,
    val map: RangeMap,
    val resumed: Boolean
) {
    private val ch: FileChannel = raf.channel
    private var hasher: MessageDigest = MessageDigest.getInstance("SHA-256")
    private var hashedUpto = 0L

    fun writeChunk(offset: Long, data: ByteArray, len: Int, crc: Int) {
        val cs = map.chunkSize.toLong()
        if (offset % cs != 0L) throw ProtocolException("unaligned chunk")
        val idx = offset / cs
        if (idx >= map.chunks || len.toLong() != map.chunkLen(idx)) throw ProtocolException("chunk out of range")
        val buf = ByteBuffer.wrap(data, Wire.DATA_HEADER_LEN, len)
        var pos = offset
        try {
            while (buf.hasRemaining()) pos += ch.write(buf, pos)
        } catch (e: IOException) {
            if (isNoSpace(e)) throw NoSpaceException(len.toLong(), Space.free(dir))
            throw e
        }
        map.setDone(idx, crc)
        if (offset == hashedUpto) {
            hasher.update(data, Wire.DATA_HEADER_LEN, len)
            hashedUpto += len
        }
    }

    /**
     * Call after every write; cheap when nothing is pending. After a resume the prefix that was
     * already received is hashed a little at a time (64 MiB per call), so ACKs keep flowing.
     */
    fun advanceHash() {
        val cs = map.chunkSize.toLong()
        if (hashedUpto < map.size && map.isDone(hashedUpto / cs)) catchUp(HASH_STEP) {}
    }

    /** Hash the done prefix, at most [budget] bytes; [tick] runs about every 5 s. */
    private fun catchUp(budget: Long, tick: () -> Unit) {
        val cs = map.chunkSize.toLong()
        val buf = ByteArray(map.chunkSize)
        var hashedNow = 0L
        var lastTick = System.nanoTime()
        while (hashedUpto < map.size && hashedNow < budget) {
            val idx = hashedUpto / cs
            if (!map.isDone(idx)) break
            val len = map.chunkLen(idx).toInt()
            readAt(hashedUpto, buf, len)
            hasher.update(buf, 0, len)
            hashedUpto += len
            hashedNow += len
            if (System.nanoTime() - lastTick > 5_000_000_000L) { tick(); lastTick = System.nanoTime() }
        }
    }

    private fun readAt(pos: Long, buf: ByteArray, len: Int) {
        val bb = ByteBuffer.wrap(buf, 0, len)
        var p = pos
        while (bb.hasRemaining()) {
            val n = ch.read(bb, p)
            if (n < 0) throw IOException("short read")
            p += n
        }
    }

    fun flush() {
        ch.force(false)
        saveMap()
    }

    private fun saveMap() {
        val obj = org.json.JSONObject().apply {
            put("v", 1); put("transferId", transferId); put("peer", peer); put("name", finalName)
            put("size", map.size); put("modified", modified); put("chunkSize", map.chunkSize)
            put("done", map.bitmapB64()); put("crc", map.crcB64())
        }
        val tmp = File(mapFile.path + ".tmp")
        try {
            java.io.FileOutputStream(tmp).use { out ->
                out.write(obj.toString().toByteArray(Charsets.UTF_8))
                out.fd.sync()
            }
            if (!tmp.renameTo(mapFile)) throw IOException("could not save range map")
        } catch (e: IOException) {
            tmp.delete()
            if (isNoSpace(e)) throw NoSpaceException(0, Space.free(dir))
            throw e
        }
    }

    /** Finish hashing; [tick] runs about every 5 s (the receiver sends PING from it). */
    fun hashHex(tick: () -> Unit = {}): String {
        catchUp(Long.MAX_VALUE, tick)
        if (hashedUpto != map.size) throw ProtocolException("hash before complete")
        return Wire.hex((hasher.clone() as MessageDigest).digest())
    }

    /** After a hash mismatch: clear chunks whose bytes on disk no longer match their stored CRC. */
    fun recheckCrcs(): List<Long> {
        val buf = ByteArray(map.chunkSize)
        val bad = ArrayList<Long>()
        for (i in 0 until map.chunks) {
            val len = map.chunkLen(i).toInt()
            readAt(i * map.chunkSize, buf, len)
            if (Crc32c.compute(buf, 0, len) != map.crc(i)) { map.clear(i); bad.add(i) }
        }
        hasher = MessageDigest.getInstance("SHA-256")
        hashedUpto = 0
        saveMap()
        return bad
    }

    /** Atomic rename to the final name (adds " (1)" etc. if taken). Returns the final file. */
    fun finish(): File {
        ch.force(true)
        raf.close()
        val target = uniqueTarget(dir, finalName)
        if (!partFile.renameTo(target)) throw IOException("could not rename the finished file")
        mapFile.delete()
        return target
    }

    fun discard() {
        try { raf.close() } catch (_: IOException) {}
        partFile.delete()
        mapFile.delete()
    }

    fun close() { try { raf.close() } catch (_: IOException) {} }

    companion object {
        /** How much of an already-received prefix [advanceHash] hashes per call. */
        const val HASH_STEP = 64L * 1024 * 1024
        private fun paths(dir: File, tid: String, name: String): Pair<File, File> {
            val t = tid.take(8)
            return File(dir, "$name.$t.wlpart") to File(dir, "$name.$t.wlpart.map")
        }

        private fun loadMap(f: File, tid: String, peer: String, of: OfferFile, chunk: Int): RangeMap? = try {
            val o = org.json.JSONObject(f.readText())
            if (o.getInt("v") != 1 || o.getString("transferId") != tid || o.getString("peer") != peer ||
                o.getLong("size") != of.size || o.getLong("modified") != of.modified || o.getInt("chunkSize") != chunk
            ) null else RangeMap.fromParts(of.size, chunk, o.getString("done"), o.getString("crc"))
        } catch (e: Exception) { null }

        fun remainingIfOpened(dir: File, tid: String, peer: String, of: OfferFile, chunk: Int): Long {
            val (part, map) = paths(dir, tid, Names.sanitize(of.name))
            val m = loadMap(map, tid, peer, of, chunk)
            return if (m != null && part.exists()) of.size - m.doneBytes() else of.size
        }

        fun open(dir: File, tid: String, peer: String, of: OfferFile, chunk: Int, pre: Preallocator): PartFile {
            val name = Names.sanitize(of.name)
            val (part, mapF) = paths(dir, tid, name)
            val existing = loadMap(mapF, tid, peer, of, chunk)
            if (existing != null && part.exists() && part.length() == of.size) {
                return PartFile(dir, name, part, mapF, tid, peer, of.modified, RandomAccessFile(part, "rw"), existing, true)
            }
            mapF.delete()
            val raf = RandomAccessFile(part, "rw")
            try {
                raf.setLength(0)
                if (of.size > 0) pre.allocate(raf, of.size)
                raf.setLength(of.size)
            } catch (e: IOException) {
                raf.close(); part.delete()
                if (isNoSpace(e)) throw NoSpaceException(of.size, Space.free(dir))
                throw e
            }
            val pf = PartFile(dir, name, part, mapF, tid, peer, of.modified, raf, RangeMap(of.size, chunk), false)
            pf.saveMap()
            return pf
        }

        fun uniqueTarget(dir: File, name: String): File {
            val first = File(dir, name)
            if (!first.exists()) return first
            val dot = name.lastIndexOf('.')
            val (stem, ext) = if (dot > 0) name.substring(0, dot) to name.substring(dot) else name to ""
            var n = 1
            while (true) {
                val c = File(dir, "$stem ($n)$ext")
                if (!c.exists()) return c
                n++
            }
        }
    }
}
