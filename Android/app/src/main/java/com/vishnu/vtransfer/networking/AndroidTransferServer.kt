package com.vishnu.vtransfer.networking

import android.content.Context
import android.util.Log
import com.vishnu.vtransfer.protocol.*
import java.io.*
import java.net.ServerSocket
import java.net.Socket

interface AndroidTransferServerListener {
    fun onTransferRequested(
        transferId: String,
        peerName: String,
        totalFiles: Int,
        totalSizeBytes: Long,
        onResponse: (Boolean) -> Unit
    )

    fun onTransferProgress(
        transferId: String,
        fileName: String,
        bytesTransferred: Long,
        totalBytes: Long,
        speedBytesPerSec: Double
    )

    fun onTransferCompleted(transferId: String, fileName: String, filePath: String)
    fun onTransferFailed(transferId: String, error: String)
}

class AndroidTransferServer(
    private val context: Context,
    private val port: Int = 52341
) {
    companion object {
        private const val TAG = "AndroidTransferServer"
    }

    private var serverSocket: ServerSocket? = null
    private var isRunning = false
    var listener: AndroidTransferServerListener? = null

    val downloadsDir: File by lazy {
        val downloads = android.os.Environment.getExternalStoragePublicDirectory(android.os.Environment.DIRECTORY_DOWNLOADS)
        val dir = File(downloads, "Wavelink")
        if (!dir.exists()) dir.mkdirs()
        dir
    }

    fun start() {
        if (isRunning) return
        isRunning = true
        Thread {
            try {
                serverSocket = ServerSocket(port)
                Log.d(TAG, "AndroidTransferServer ready on port $port")
                while (isRunning && !serverSocket!!.isClosed) {
                    val clientSocket = serverSocket!!.accept()
                    clientSocket.tcpNoDelay = true
                    clientSocket.receiveBufferSize = 256 * 1024
                    Thread { handleClient(clientSocket) }.start()
                }
            } catch (e: Exception) {
                Log.e(TAG, "Server loop error: ${e.message}")
            }
        }.start()
    }

    fun stop() {
        isRunning = false
        try {
            serverSocket?.close()
        } catch (_: Exception) {}
        serverSocket = null
    }

    private fun handleClient(socket: Socket) {
        var currentTransferId: String? = null
        var currentFileName = "Remote_File"
        var currentFileSizeBytes = 0L
        var bytesReceived = 0L
        var bufferedOutputStream: BufferedOutputStream? = null
        var currentFile: File? = null
        var startTimeMs = System.currentTimeMillis()
        var lastProgressUpdateMs = 0L

        try {
            val inputStream = DataInputStream(socket.getInputStream())
            val outputStream = DataOutputStream(socket.getOutputStream())

            val realDeviceName = DeviceNameProvider.getDeviceName(context)
            try {
                outputStream.write("AETHERLINK_NAME:$realDeviceName\n".toByteArray(Charsets.UTF_8))
                outputStream.flush()
            } catch (_: Exception) {}

            while (isRunning && !socket.isClosed) {
                val headerBytes = ByteArray(FrameHeader.HEADER_SIZE)
                try {
                    inputStream.readFully(headerBytes)
                } catch (e: EOFException) {
                    break
                }

                val header = FrameHeader.decode(headerBytes) ?: break
                val payloadLen = header.payloadLength.toInt() and 0xFFFF
                val payload = ByteArray(payloadLen)
                if (payloadLen > 0) {
                    inputStream.readFully(payload)
                }

                when (header.messageType) {
                    MessageType.HELLO -> {
                        val info = DeviceInfoPayload(
                            deviceId = android.provider.Settings.Secure.getString(context.contentResolver, android.provider.Settings.Secure.ANDROID_ID) ?: "android-device-1",
                            deviceName = realDeviceName,
                            deviceType = "android"
                        )
                        // Version negotiation (protocol-v2.md section 2): tell v2 senders where v2 is.
                        val helloJson = org.json.JSONObject(info.toJson())
                            .put("protocolVersion", 2)
                            .put("v2Port", com.vishnu.vtransfer.v2.android.V2Controller.V2_PORT)
                            .toString()
                        val respFrame = Frame.create(MessageType.HELLO, helloJson.toByteArray(Charsets.UTF_8))
                        outputStream.write(respFrame.encode())
                        outputStream.flush()
                    }
                    MessageType.TRANSFER_REQ -> {
                        val payloadStr = String(payload, Charsets.UTF_8)
                        val req = TransferRequestPayload.fromJson(payloadStr)
                        currentTransferId = req.transferId
                        currentFileSizeBytes = req.totalSizeBytes
                        startTimeMs = System.currentTimeMillis()

                        val resp = TransferResponsePayload(transferId = req.transferId, accepted = true)
                        val respFrame = Frame.create(MessageType.TRANSFER_RESP, resp.toJson().toByteArray(Charsets.UTF_8))
                        outputStream.write(respFrame.encode())
                        outputStream.flush()

                        listener?.onTransferRequested(
                            transferId = req.transferId,
                            peerName = "Mac",
                            totalFiles = req.totalFiles,
                            totalSizeBytes = req.totalSizeBytes
                        ) { _ -> }
                    }
                    MessageType.FILE_META -> {
                        val payloadStr = String(payload, Charsets.UTF_8)
                        val meta = FileMetadataPayload.fromJson(payloadStr)
                        currentFileName = meta.name
                        currentFileSizeBytes = meta.totalSizeBytes
                        bytesReceived = 0L

                        currentFile = File(downloadsDir, meta.name)
                        bufferedOutputStream = BufferedOutputStream(FileOutputStream(currentFile!!), 256 * 1024)
                    }
                    MessageType.FILE_CHUNK -> {
                        bufferedOutputStream?.write(payload)
                        bytesReceived += payload.size

                        val now = System.currentTimeMillis()
                        if (now - lastProgressUpdateMs > 150 || bytesReceived >= currentFileSizeBytes) {
                            lastProgressUpdateMs = now
                            val elapsedSec = (now - startTimeMs) / 1000.0
                            val speed = if (elapsedSec > 0) bytesReceived / elapsedSec else 0.0

                            currentTransferId?.let { id ->
                                listener?.onTransferProgress(
                                    transferId = id,
                                    fileName = currentFileName,
                                    bytesTransferred = bytesReceived,
                                    totalBytes = currentFileSizeBytes,
                                    speedBytesPerSec = speed
                                )
                            }
                        }
                    }
                    MessageType.TRANSFER_DONE -> {
                        bufferedOutputStream?.flush()
                        bufferedOutputStream?.close()
                        bufferedOutputStream = null

                        currentTransferId?.let { id ->
                            listener?.onTransferCompleted(
                                transferId = id,
                                fileName = currentFileName,
                                filePath = currentFile?.absolutePath ?: ""
                            )
                            com.vishnu.vtransfer.service.TransferForegroundService.showCompletionNotification(
                                context,
                                "File Received",
                                "Received $currentFileName in Downloads/Wavelink",
                                isSuccess = true
                            )
                        }

                        try {
                            val ackFrame = Frame.create(MessageType.TRANSFER_DONE_ACK, ByteArray(0))
                            outputStream.write(ackFrame.encode())
                            outputStream.flush()
                        } catch (_: Exception) {}
                        break
                    }
                    else -> {}
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Client error: ${e.message}")
            currentTransferId?.let { id ->
                listener?.onTransferFailed(id, e.message ?: "Transfer error")
            }
        } finally {
            try {
                bufferedOutputStream?.flush()
                bufferedOutputStream?.close()
            } catch (_: Exception) {}
            try {
                socket.close()
            } catch (_: Exception) {}
        }
    }
}
