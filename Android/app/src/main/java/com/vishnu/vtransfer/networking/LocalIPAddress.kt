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

    /**
     * Host for the browser page's QR code, ready for a URL. Same rules as the Mac and Windows apps:
     * a private IPv4 (10/8, 172.16/12, 192.168/16) first, Wi-Fi and hotspot interfaces before others;
     * else a global, then unique-local IPv6 in brackets. Mobile-data interfaces are never used.
     * When this phone is the hotspot, its hotspot interface (ap0, swlan0, wlan1, softap...) is picked.
     */
    fun browserHost(): String? {
        val skip = listOf("tun", "ppp", "dummy", "rmnet", "v4-", "sit", "ccmni", "ccemni", "seth", "clat", "pdp", "radio", "ip6tnl", "lo")
        val preferred = listOf("wlan", "swlan", "ap", "softap", "eth", "rndis", "usb", "bt-pan")
        val v4 = ArrayList<Pair<String, String>>()
        val v6 = ArrayList<Pair<String, String>>()
        try {
            for (intf in Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!intf.isUp || intf.isLoopback) continue
                val name = intf.name.lowercase()
                if (skip.any { name.startsWith(it) }) continue
                for (addr in Collections.list(intf.inetAddresses)) {
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                    val host = (addr.hostAddress ?: continue).substringBefore('%')
                    if (addr is java.net.Inet4Address) v4.add(name to host) else v6.add(name to host)
                }
            }
        } catch (_: Exception) { return null }
        val rank = { n: String -> if (preferred.any { n.startsWith(it) }) 0 else 1 }
        v4.sortedBy { rank(it.first) }.firstOrNull { isPrivateV4(it.second) }?.let { return it.second }
        for (kind in listOf(1, 2)) {
            v6.sortedBy { rank(it.first) }.firstOrNull { v6Kind(it.second) == kind }?.let { return "[${it.second}]" }
        }
        return null
    }

    fun isPrivateV4(ip: String): Boolean {
        val p = ip.split('.').mapNotNull { it.toIntOrNull() }
        if (p.size != 4) return false
        return p[0] == 10 || (p[0] == 172 && p[1] in 16..31) || (p[0] == 192 && p[1] == 168)
    }

    /** 1 = global unicast (2000::/3), 2 = unique local (fc00::/7), 0 = other. */
    fun v6Kind(ip: String): Int {
        val head = ip.substringBefore(':').ifEmpty { "0" }
        val v = head.toIntOrNull(16) ?: return 0
        return when {
            (v and 0xe000) == 0x2000 -> 1
            (v and 0xfe00) == 0xfc00 -> 2
            else -> 0
        }
    }
}
