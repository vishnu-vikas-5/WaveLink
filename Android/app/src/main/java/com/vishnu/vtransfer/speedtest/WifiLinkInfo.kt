package com.vishnu.vtransfer.speedtest

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build

/** Wi-Fi band and link speed as the OS reports them, where it does. */
data class WifiLinkInfo(val band: String?, val linkSpeedMbps: Int?, val txLinkSpeedMbps: Int?) {
    val summary: String
        get() {
            val parts = mutableListOf<String>()
            band?.let { parts += "Wi-Fi band: $it" }
            linkSpeedMbps?.let { parts += "link speed: $it Mbps" }
            txLinkSpeedMbps?.let { parts += "transmit link speed: $it Mbps" }
            if (band == "2.4 GHz") parts += "2.4 GHz is usually too slow for 20 GB in 20 minutes; use 5 GHz if you can"
            return if (parts.isEmpty()) "Wi-Fi band and link speed not available" else parts.joinToString(", ")
        }

    companion object {
        fun bandFor(frequencyMhz: Int): String? = when (frequencyMhz) {
            in 2400..2500 -> "2.4 GHz"
            in 4900..5900 -> "5 GHz"
            in 5925..7125 -> "6 GHz"
            else -> null
        }

        @Suppress("DEPRECATION")
        fun current(context: Context): WifiLinkInfo {
            val info: WifiInfo? = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    val cm = context.getSystemService(ConnectivityManager::class.java)
                    cm?.getNetworkCapabilities(cm.activeNetwork)?.transportInfo as? WifiInfo
                } else {
                    (context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager)?.connectionInfo
                }
            } catch (_: Exception) { null }
            if (info == null) return WifiLinkInfo(null, null, null)
            val link = info.linkSpeed.takeIf { it > 0 }
            val tx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) info.txLinkSpeedMbps.takeIf { it > 0 } else null
            return WifiLinkInfo(bandFor(info.frequency), link, tx)
        }
    }
}
