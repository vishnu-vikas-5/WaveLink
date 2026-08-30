package com.vishnu.vtransfer.networking

import java.net.NetworkInterface
import java.util.Collections

object LocalIPAddress {
    fun getLocalIP(): String {
        var wifiAddress: String? = null
        var fallbackAddress: String? = null
        val ignoredPrefixes = listOf("tun", "ppp", "dummy", "rmnet", "v4-utun", "sit")
        try {
            val interfaces = Collections.list(NetworkInterface.getNetworkInterfaces())
            for (intf in interfaces) {
                val name = intf.name.lowercase()
                if (ignoredPrefixes.any { name.startsWith(it) }) continue

                val addrs = Collections.list(intf.inetAddresses)
                for (addr in addrs) {
                    if (!addr.isLoopbackAddress) {
                        val host = addr.hostAddress ?: continue
                        if (host.indexOf(':') < 0 && !host.startsWith("169.254") && !host.startsWith("127.")) {
                            if (name.contains("wlan") || name.contains("swlan")) {
                                wifiAddress = host
                                break
                            } else if (fallbackAddress == null) {
                                fallbackAddress = host
                            }
                        }
                    }
                }
            }
        } catch (_: Exception) {}
        return wifiAddress ?: fallbackAddress ?: "127.0.0.1"
    }
}
