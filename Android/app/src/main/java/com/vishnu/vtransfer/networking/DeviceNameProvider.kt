package com.vishnu.vtransfer.networking

import android.content.Context
import android.os.Build
import android.provider.Settings

object DeviceNameProvider {
    fun getDeviceName(context: Context): String {
        return try {
            val userDeviceName = Settings.Global.getString(context.contentResolver, "device_name")
                ?: Settings.Secure.getString(context.contentResolver, "bluetooth_name")
            if (!userDeviceName.isNullOrBlank()) {
                userDeviceName
            } else {
                val model = Build.MODEL
                val manufacturer = Build.MANUFACTURER
                if (model.lowercase().startsWith(manufacturer.lowercase())) {
                    model.replaceFirstChar { if (it.isLowerCase()) it.titlecase() else it.toString() }
                } else {
                    "${manufacturer.replaceFirstChar { if (it.isLowerCase()) it.titlecase() else it.toString() }} $model"
                }
            }
        } catch (e: Exception) {
            Build.MODEL
        }
    }
}
