package com.vishnu.vtransfer.networking

import android.content.Context
import android.net.wifi.WifiManager
import android.util.Log
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

class AndroidUdpBeacon(private val context: Context) {
    companion object {
        private const val TAG = "AndroidUdpBeacon"
        private const val BEACON_PORT = 52342
    }

    private var isRunning = false
    private var multicastLock: WifiManager.MulticastLock? = null

    fun start(deviceName: String, localIp: String, port: Int = 52341) {
        if (isRunning) return
        isRunning = true

        try {
            val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("AetherLinkMulticastLock").apply {
                setReferenceCounted(true)
                acquire()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to acquire multicast lock: ${e.message}")
        }

        Thread {
            var socket: DatagramSocket? = null
            try {
                socket = DatagramSocket()
                socket.broadcast = true

                val message = "AETHERLINK_BEACON:NAME=$deviceName:IP=$localIp:PORT=$port"
                val bytes = message.toByteArray(Charsets.UTF_8)

                val bcastAddr = InetAddress.getByName("255.255.255.255")

                while (isRunning) {
                    try {
                        val packet = DatagramPacket(bytes, bytes.size, bcastAddr, BEACON_PORT)
                        socket.send(packet)

                        val currentIp = LocalIPAddress.getLocalIP() ?: localIp
                        val subnetAddr = getSubnetBroadcastAddress(currentIp)
                        if (subnetAddr != null) {
                            val subPacket = DatagramPacket(bytes, bytes.size, subnetAddr, BEACON_PORT)
                            socket.send(subPacket)
                        }
                    } catch (e: Exception) {
                        Log.e(TAG, "Error sending UDP beacon: ${e.message}")
                    }
                    Thread.sleep(1500)
                }
            } catch (e: Exception) {
                Log.e(TAG, "UDP Beacon loop error: ${e.message}")
            } finally {
                socket?.close()
                try {
                    multicastLock?.let {
                        if (it.isHeld) it.release()
                    }
                } catch (_: Exception) {}
            }
        }.start()
    }

    fun stop() {
        isRunning = false
    }

    private fun getSubnetBroadcastAddress(ipStr: String): InetAddress? {
        return try {
            val parts = ipStr.split(".")
            if (parts.size == 4) {
                InetAddress.getByName("${parts[0]}.${parts[1]}.${parts[2]}.255")
            } else null
        } catch (e: Exception) {
            null
        }
    }
}
