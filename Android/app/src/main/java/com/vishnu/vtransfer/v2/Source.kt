package com.vishnu.vtransfer.v2

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel

/** Something a sender can send. Reads are positional so any range can be re-sent. */
interface Source {
    val name: String
    val size: Long
    /** Unix seconds; with [size] it identifies this version of the source for resume. */
    val modified: Long
    fun readAt(offset: Long, buf: ByteArray, off: Int, len: Int)
}

/** A FileChannel-backed source: works for files and for Android content URIs opened as a file descriptor. */
open class ChannelSource(
    override val name: String,
    override val size: Long,
    override val modified: Long,
    private val channel: FileChannel
) : Source {
    override fun readAt(offset: Long, buf: ByteArray, off: Int, len: Int) {
        val bb = ByteBuffer.wrap(buf, off, len)
        var p = offset
        while (bb.hasRemaining()) {
            val n = channel.read(bb, p)
            if (n < 0) throw IOException("source ended early")
            p += n
        }
    }
}

class FileSource(file: File) : ChannelSource(
    file.name, file.length(), file.lastModified() / 1000, RandomAccessFile(file, "r").channel
)

/** Deterministic pseudo-random bytes for tests and benchmarks (no disk read). */
class GeneratedSource(override val name: String, override val size: Long, private val seed: Long) : Source {
    override val modified: Long = 1_700_000_000
    override fun readAt(offset: Long, buf: ByteArray, off: Int, len: Int) {
        if (offset + len > size) throw IOException("past end")
        for (i in 0 until len) {
            val pos = offset + i
            val word = mix(seed xor (pos ushr 3))
            buf[off + i] = (word ushr (((pos and 7).toInt()) * 8)).toByte()
        }
    }
    private fun mix(z0: Long): Long {
        var z = z0 + -0x61c8864680b583ebL
        z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
        z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
        return z xor (z ushr 31)
    }
}
