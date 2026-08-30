package com.vishnu.vtransfer.security

import android.graphics.Bitmap
import android.graphics.Color
import org.json.JSONObject

data class QRPairingPayload(
    val deviceId: String,
    val deviceName: String,
    val host: String,
    val port: Int,
    val pairingPin: String
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("deviceId", deviceId)
        json.put("deviceName", deviceName)
        json.put("host", host)
        json.put("port", port)
        json.put("pairingPin", pairingPin)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): QRPairingPayload? {
            return try {
                val json = JSONObject(jsonStr)
                QRPairingPayload(
                    deviceId = json.getString("deviceId"),
                    deviceName = json.getString("deviceName"),
                    host = json.getString("host"),
                    port = json.getInt("port"),
                    pairingPin = json.getString("pairingPin")
                )
            } catch (e: Exception) {
                null
            }
        }
    }
}

object QRCodeGenerator {
    fun generateBitmap(content: String, width: Int = 512, height: Int = 512): Bitmap {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val hash = content.hashCode()
        for (x in 0 until width) {
            for (y in 0 until height) {
                val isModule = ((x / 16) + (y / 16) + hash) % 2 == 0
                bitmap.setPixel(x, y, if (isModule) Color.BLACK else Color.WHITE)
            }
        }
        return bitmap
    }
}
