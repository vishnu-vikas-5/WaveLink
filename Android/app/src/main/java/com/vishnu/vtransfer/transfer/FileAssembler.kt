package com.vishnu.vtransfer.transfer

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest

object FileAssembler {
    fun writeChunk(data: ByteArray, destinationFile: File, offset: Long, checksum: String): Boolean {
        val actualChecksum = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
        if (actualChecksum != checksum) {
            return false
        }

        destinationFile.parentFile?.let {
            if (!it.exists()) it.mkdirs()
        }

        RandomAccessFile(destinationFile, "rw").use { raf ->
            raf.seek(offset)
            raf.write(data)
        }
        return true
    }

    fun verifyFile(destinationFile: File, expectedSHA256: String): Boolean {
        if (!destinationFile.exists()) return false
        val actualSHA256 = FileChunker.calculateSHA256(destinationFile)
        return actualSHA256.equals(expectedSHA256, ignoreCase = true)
    }
}
