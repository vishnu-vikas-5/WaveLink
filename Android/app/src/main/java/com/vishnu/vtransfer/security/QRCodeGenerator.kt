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
    /** A real, scannable QR code (ZXing). The old version drew a placeholder pattern. */
    fun generateBitmap(content: String, width: Int = 512, height: Int = 512): Bitmap {
        val hints = mapOf(com.google.zxing.EncodeHintType.MARGIN to 2, com.google.zxing.EncodeHintType.ERROR_CORRECTION to com.google.zxing.qrcode.decoder.ErrorCorrectionLevel.M)
        val m = com.google.zxing.qrcode.QRCodeWriter().encode(content, com.google.zxing.BarcodeFormat.QR_CODE, width, height, hints)
        val px = IntArray(m.width * m.height) { i -> if (m.get(i % m.width, i / m.width)) Color.BLACK else Color.WHITE }
        return Bitmap.createBitmap(px, m.width, m.height, Bitmap.Config.ARGB_8888)
    }
}
