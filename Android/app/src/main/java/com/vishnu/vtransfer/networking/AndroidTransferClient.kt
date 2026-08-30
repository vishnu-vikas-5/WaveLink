package com.vishnu.vtransfer.networking

import com.vishnu.vtransfer.protocol.Frame
import com.vishnu.vtransfer.protocol.FrameHeader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.Socket

class AndroidTransferClient {
    private var socket: Socket? = null
    private var outputStream: DataOutputStream? = null
    private var inputStream: DataInputStream? = null

    suspend fun connect(host: String, port: Int, timeoutMs: Int = 5000): Boolean = withContext(Dispatchers.IO) {
        try {
            disconnect()
            val s = Socket()
            s.soTimeout = 10000
            s.setSoLinger(true, 15) // Enable SO_LINGER so kernel TCP buffer flushes before socket close
            s.tcpNoDelay = true
            s.connect(InetSocketAddress(host, port), timeoutMs)
            socket = s
            outputStream = DataOutputStream(s.getOutputStream())
            inputStream = DataInputStream(s.getInputStream())
            true
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    suspend fun sendFrame(frame: Frame): Boolean = withContext(Dispatchers.IO) {
        try {
            val bytes = frame.encode()
            outputStream?.write(bytes)
            outputStream?.flush()
            true
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    suspend fun receiveFrame(timeoutMs: Int = 15000): Frame? = withContext(Dispatchers.IO) {
        try {
            val s = socket ?: return@withContext null
            val oldTimeout = s.soTimeout
            s.soTimeout = timeoutMs

            val dis = inputStream ?: return@withContext null
            val headerBytes = ByteArray(FrameHeader.HEADER_SIZE)
            dis.readFully(headerBytes)
            val header = FrameHeader.decode(headerBytes) ?: return@withContext null

            val payloadLength = header.payloadLength.toInt() and 0xFFFF
            val payload = ByteArray(payloadLength)
            if (payloadLength > 0) {
                dis.readFully(payload)
            }

            s.soTimeout = oldTimeout
            Frame(header, payload)
        } catch (e: Exception) {
            e.printStackTrace()
            null
        }
    }

    suspend fun disconnect() = withContext(Dispatchers.IO) {
        try {
            outputStream?.flush()
            socket?.close()
        } catch (_: Exception) {}
        socket = null
        outputStream = null
        inputStream = null
    }
}
