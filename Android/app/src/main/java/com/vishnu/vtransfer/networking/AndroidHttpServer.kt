package com.vishnu.vtransfer.networking

import android.content.Context
import android.media.MediaScannerConnection
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.widget.Toast
import kotlinx.coroutines.*
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.RandomAccessFile
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder

interface AndroidHttpServerListener {
    fun onTransferProgress(fileName: String, bytesTransferred: Long, totalBytes: Long, speedBytesPerSec: Double)
    fun onTransferCompleted(fileName: String, filePath: String)
    fun onTransferFailed(fileName: String, error: String)
}

class AndroidHttpServer(
    private val context: Context,
    private val port: Int = 52341,
    var listener: AndroidHttpServerListener? = null
) {
    companion object {
        private const val TAG = "AndroidHttpServer"
    }

    private var serverSocket: ServerSocket? = null
    private var isRunning = false
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    val downloadsDir: File by lazy {
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "AetherLink")
        if (!dir.exists()) dir.mkdirs()
        dir
    }

    fun start() {
        if (isRunning) return
        isRunning = true
        scope.launch {
            try {
                serverSocket = ServerSocket(port)
                Log.d(TAG, "AndroidHttpServer listening on port $port")
                while (isRunning && isActive) {
                    val socket = serverSocket?.accept() ?: break
                    launch { handleSocket(socket) }
                }
            } catch (e: Exception) {
                if (isRunning) Log.e(TAG, "AndroidHttpServer error", e)
            }
        }
    }

    fun stop() {
        isRunning = false
        try { serverSocket?.close() } catch (_: Exception) {}
        serverSocket = null
        scope.cancel()
    }

    private suspend fun handleSocket(socket: Socket) = withContext(Dispatchers.IO) {
        try {
            val inputStream = socket.getInputStream()
            val outputStream = socket.getOutputStream()
            val reader = BufferedReader(InputStreamReader(inputStream, Charsets.ISO_8859_1))

            val headerLines = mutableListOf<String>()
            var line: String?
            while (reader.readLine().also { line = it } != null) {
                if (line.isNullOrEmpty()) break
                headerLines.add(line!!)
            }

            if (headerLines.isEmpty()) {
                socket.close()
                return@withContext
            }

            val requestLine = headerLines.first()
            if (requestLine.startsWith("POST /send")) {
                var fileName = "Received_File"
                var fileSize = 0L

                for (hdr in headerLines) {
                    val lower = hdr.lowercase()
                    if (lower.startsWith("x-file-name:")) {
                        val raw = hdr.substring("x-file-name:".length).trim()
                        fileName = try { URLDecoder.decode(raw, "UTF-8") } catch (_: Exception) { raw }
                    } else if (lower.startsWith("x-file-size:")) {
                        fileSize = hdr.substring("x-file-size:".length).trim().toLongOrNull() ?: 0L
                    } else if (lower.startsWith("content-length:") && fileSize == 0L) {
                        fileSize = hdr.substring("content-length:".length).trim().toLongOrNull() ?: 0L
                    }
                }

                val destFile = File(downloadsDir, fileName)
                val fileWriter = RandomAccessFile(destFile, "rw")
                fileWriter.setLength(0)

                val buffer = ByteArray(65536)
                var bytesReceived = 0L
                val startTimeMs = System.currentTimeMillis()

                while (isRunning && !socket.isClosed) {
                    val read = inputStream.read(buffer)
                    if (read == -1) break

                    fileWriter.write(buffer, 0, read)
                    bytesReceived += read

                    val elapsedSec = (System.currentTimeMillis() - startTimeMs) / 1000.0
                    val speed = if (elapsedSec > 0) bytesReceived / elapsedSec else 0.0

                    listener?.onTransferProgress(fileName, bytesReceived, maxOf(fileSize, bytesReceived), speed)

                    if (fileSize > 0 && bytesReceived >= fileSize) break
                }

                fileWriter.close()

                val response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                outputStream.write(response.toByteArray(Charsets.UTF_8))
                outputStream.flush()
                socket.close()

                val savedPath = destFile.absolutePath
                MediaScannerConnection.scanFile(context, arrayOf(savedPath), null, null)

                Handler(Looper.getMainLooper()).post {
                    Toast.makeText(context, "Received $fileName in Downloads/AetherLink", Toast.LENGTH_LONG).show()
                }

                listener?.onTransferCompleted(fileName, savedPath)
            } else {
                val response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                outputStream.write(response.toByteArray(Charsets.UTF_8))
                outputStream.flush()
                socket.close()
            }
        } catch (e: Exception) {
            Log.d(TAG, "Socket handler finished: ${e.message}")
            try { socket.close() } catch (_: Exception) {}
        }
    }
}
