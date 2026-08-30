package com.vishnu.vtransfer.transfer

import android.content.Context
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.security.MessageDigest

data class FileChunk(
    val chunkIndex: Int,
    val offset: Long,
    val data: ByteArray,
    val sha256Checksum: String
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (javaClass != other?.javaClass) return false
        other as FileChunk
        if (chunkIndex != other.chunkIndex) return false
        if (offset != other.offset) return false
        if (!data.contentEquals(other.data)) return false
        if (sha256Checksum != other.sha256Checksum) return false
        return true
    }

    override fun hashCode(): Int {
        var result = chunkIndex
        result = 31 * result + offset.hashCode()
        result = 31 * result + data.contentHashCode()
        result = 31 * result + sha256Checksum.hashCode()
        return result
    }
}

object FileChunker {
    const val DEFAULT_CHUNK_SIZE: Int = 32_768 // 32 KiB chunk safely within UInt16 frame payload limit

    fun calculateSHA256(inputStream: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(DEFAULT_CHUNK_SIZE)
        var read: Int
        while (inputStream.read(buffer).also { read = it } != -1) {
            digest.update(buffer, 0, read)
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    fun calculateSHA256(file: File): String {
        return file.inputStream().use { calculateSHA256(it) }
    }

    fun calculateSHA256(context: Context, uri: Uri): String {
        return context.contentResolver.openInputStream(uri)?.use { calculateSHA256(it) } ?: ""
    }

    fun readChunk(file: File, chunkIndex: Int, chunkSize: Int = DEFAULT_CHUNK_SIZE): FileChunk? {
        val offset = chunkIndex.toLong() * chunkSize.toLong()
        if (offset >= file.length()) return null

        val buffer = ByteArray(chunkSize)
        val readBytes: Int = file.inputStream().use { stream ->
            stream.skip(offset)
            stream.read(buffer)
        }

        if (readBytes <= 0) return null

        val chunkData = if (readBytes == chunkSize) buffer else buffer.copyOf(readBytes)
        val checksum = MessageDigest.getInstance("SHA-256").digest(chunkData).joinToString("") { "%02x".format(it) }
        return FileChunk(chunkIndex, offset, chunkData, checksum)
    }

    fun readChunk(context: Context, uri: Uri, chunkIndex: Int, chunkSize: Int = DEFAULT_CHUNK_SIZE): FileChunk? {
        val offset = chunkIndex.toLong() * chunkSize.toLong()
        val inputStream = context.contentResolver.openInputStream(uri) ?: return null
        val buffer = ByteArray(chunkSize)

        inputStream.use { stream ->
            stream.skip(offset)
            val readBytes = stream.read(buffer)
            if (readBytes <= 0) return null

            val chunkData = if (readBytes == chunkSize) buffer else buffer.copyOf(readBytes)
            val checksum = MessageDigest.getInstance("SHA-256").digest(chunkData).joinToString("") { "%02x".format(it) }
            return FileChunk(chunkIndex, offset, chunkData, checksum)
        }
    }
}
