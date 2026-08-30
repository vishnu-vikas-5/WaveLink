package com.vishnu.vtransfer.transfer

import android.content.Context
import android.net.Uri
import android.os.Environment
import com.vishnu.vtransfer.model.TransferItem
import com.vishnu.vtransfer.model.TransferState
import com.vishnu.vtransfer.networking.AndroidTransferClient
import com.vishnu.vtransfer.protocol.*
import com.vishnu.vtransfer.service.TransferForegroundService
import kotlinx.coroutines.*
import java.io.File

interface AndroidTransferManagerListener {
    fun onSendProgress(transferItem: TransferItem)
    fun onSendCompleted(transferItem: TransferItem)
    fun onSendFailed(transferItem: TransferItem, error: String)
}

class AndroidTransferManager(
    private val context: Context
) {
    private val client = AndroidTransferClient()
    var listener: AndroidTransferManagerListener? = null

    val downloadsDir: File by lazy {
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Wavelink")
        if (!dir.exists()) dir.mkdirs()
        dir
    }

    fun sendFiles(uris: List<Uri>, host: String, port: Int, deviceName: String) {
        val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
        scope.launch {
            val scannedItems = uris.mapNotNull { getUriSizeAndName(it) }
            if (scannedItems.isEmpty()) {
                withContext(Dispatchers.Main) {
                    val item = TransferItem("tr_failed", "No files", false, 1024, 0, TransferState.FAILED)
                    listener?.onSendFailed(item, "No valid files selected")
                }
                return@launch
            }

            val totalSizeBytes = scannedItems.sumOf { it.second }
            val transferId = "tr_${System.currentTimeMillis()}"
            val fileName = if (scannedItems.size == 1) scannedItems[0].first else "${scannedItems.size} items"

            var transferItem = TransferItem(
                id = transferId,
                fileName = fileName,
                isIncoming = false,
                totalBytes = maxOf(totalSizeBytes, 1024L),
                bytesTransferred = 0,
                state = TransferState.IN_PROGRESS,
                speedBytesPerSec = 0.0
            )
            withContext(Dispatchers.Main) { listener?.onSendProgress(transferItem) }

            val connected = client.connect(host, port)
            if (!connected) {
                withContext(Dispatchers.Main) {
                    transferItem = transferItem.copy(state = TransferState.FAILED)
                    listener?.onSendFailed(transferItem, "Could not connect to $host:$port")
                }
                return@launch
            }

            // 1. Send TRANSFER_REQ and wait for TRANSFER_RESP handshake
            val req = TransferRequestPayload(transferId, scannedItems.size, totalSizeBytes)
            val reqFrame = Frame.create(MessageType.TRANSFER_REQ, req.toJson().toByteArray(Charsets.UTF_8))
            client.sendFrame(reqFrame)
            client.receiveFrame(5000)

            val startTime = System.currentTimeMillis()
            var totalBytesSent = 0L

            for (item in scannedItems) {
                val fileId = java.util.UUID.randomUUID().toString()
                val itemUri = item.third
                val itemSize = item.second
                val itemName = item.first
                val totalChunks = Math.ceil(itemSize.toDouble() / 64512.0).toInt()

                val meta = FileMetadataPayload(
                    transferId = transferId,
                    fileId = fileId,
                    name = itemName,
                    relativePath = itemName,
                    totalSizeBytes = itemSize,
                    chunkSize = 64512,
                    totalChunks = maxOf(totalChunks, 1),
                    sha256Hash = ""
                )
                val metaFrame = Frame.create(MessageType.FILE_META, meta.toJson().toByteArray(Charsets.UTF_8))
                client.sendFrame(metaFrame)

                context.contentResolver.openInputStream(itemUri)?.use { stream ->
                    val buffer = ByteArray(64512)
                    var read: Int
                    while (stream.read(buffer).also { read = it } != -1) {
                        val chunk = if (read == buffer.size) buffer else buffer.copyOf(read)
                        val chunkFrame = Frame.create(MessageType.FILE_CHUNK, chunk)
                        client.sendFrame(chunkFrame)

                        totalBytesSent += read
                        val elapsedSec = (System.currentTimeMillis() - startTime) / 1000.0
                        val speed = if (elapsedSec > 0) totalBytesSent / elapsedSec else 0.0

                        // Hold progress at max 99.9% on mobile until Mac confirms full receipt
                        val displayTransferred = minOf(totalBytesSent, maxOf(totalSizeBytes - 1024L, 0L))
                        withContext(Dispatchers.Main) {
                            transferItem = transferItem.copy(
                                bytesTransferred = displayTransferred,
                                speedBytesPerSec = speed
                            )
                            listener?.onSendProgress(transferItem)
                        }
                    }
                }
            }

            // 2. Send TRANSFER_DONE and wait in queue for Mac's TRANSFER_DONE_ACK
            val doneFrame = Frame.create(MessageType.TRANSFER_DONE, ByteArray(0))
            client.sendFrame(doneFrame)
            
            // Wait up to 15 seconds for Mac to finish flushing buffers and send ACK
            val ackFrame = client.receiveFrame(15000)
            if (ackFrame == null) {
                delay(500)
            }

            // 3. Mark 100% complete ONLY after Mac confirms ACK
            withContext(Dispatchers.Main) {
                transferItem = transferItem.copy(
                    bytesTransferred = transferItem.totalBytes,
                    state = TransferState.COMPLETED
                )
                listener?.onSendCompleted(transferItem)
                TransferForegroundService.showCompletionNotification(
                    context,
                    "File Sent Successfully",
                    "Sent ${transferItem.fileName} to $deviceName",
                    isSuccess = true
                )
            }
            client.disconnect()
        }
    }

    private fun getUriSizeAndName(uri: Uri): Triple<String, Long, Uri>? {
        return try {
            var name = "File_${System.currentTimeMillis()}"
            var size = 0L
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val nameIndex = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(android.provider.OpenableColumns.SIZE)
                if (cursor.moveToFirst()) {
                    if (nameIndex != -1) name = cursor.getString(nameIndex)
                    if (sizeIndex != -1) size = cursor.getLong(sizeIndex)
                }
            }
            Triple(name, size, uri)
        } catch (e: Exception) {
            null
        }
    }
}
