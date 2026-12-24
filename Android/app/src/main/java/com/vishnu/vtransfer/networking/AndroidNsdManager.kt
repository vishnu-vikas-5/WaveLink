package com.vishnu.vtransfer.networking

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import com.vishnu.vtransfer.model.Device
import com.vishnu.vtransfer.model.DeviceKind
import com.vishnu.vtransfer.model.DeviceStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.nio.charset.StandardCharsets
import java.util.UUID

class AndroidNsdManager(
    private val context: Context,
    private val deviceId: String = UUID.randomUUID().toString(),
    private val deviceName: String = DeviceNameProvider.getDeviceName(context)
) {
    companion object {
        const val SERVICE_TYPE = "_vtransfer._tcp."
        const val TAG = "AndroidNsdManager"
    }

    private val nsdManager: NsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager

    private val _discoveredDevices = MutableStateFlow<List<Device>>(emptyList())
    val discoveredDevices: StateFlow<List<Device>> = _discoveredDevices.asStateFlow()

    private val deviceMap = mutableMapOf<String, Device>()

    private var registrationListener: NsdManager.RegistrationListener? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    fun startAdvertising(port: Int = 52341) {
        if (registrationListener != null) return

        val serviceInfo = NsdServiceInfo().apply {
            serviceName = deviceName
            serviceType = SERVICE_TYPE
            this.port = port
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
                setAttribute("name", deviceName)
                setAttribute("kind", "android")
                // v2 alongside v1: old peers ignore these keys (see protocol-v2.md section 1).
                setAttribute("pv", "2")
                setAttribute("p2", com.vishnu.vtransfer.v2.android.V2Controller.V2_PORT.toString())
                setAttribute("id", deviceId)
            }
        }

        registrationListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(NsdServiceInfo: NsdServiceInfo) {
                Log.d(TAG, "NSD Service registered: ${NsdServiceInfo.serviceName}")
            }

            override fun onRegistrationFailed(arg0: NsdServiceInfo, arg1: Int) {
                Log.e(TAG, "NSD Registration failed: $arg1")
            }

            override fun onServiceUnregistered(arg0: NsdServiceInfo) {
                Log.d(TAG, "NSD Service unregistered")
            }

            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.e(TAG, "NSD Unregistration failed: $errorCode")
            }
        }

        try {
            nsdManager.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, registrationListener)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to register NSD service", e)
        }
    }

    fun stopAdvertising() {
        registrationListener?.let {
            try {
                nsdManager.unregisterService(it)
            } catch (e: Exception) {
                Log.e(TAG, "Error unregistering service", e)
            }
        }
        registrationListener = null
    }

    fun startDiscovery() {
        if (discoveryListener != null) return

        discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {
                Log.d(TAG, "Service discovery started")
            }

            override fun onServiceFound(service: NsdServiceInfo) {
                Log.d(TAG, "Service found: ${service.serviceName}")
                if (service.serviceName.equals(deviceName, ignoreCase = true) || service.serviceName.contains(deviceName, ignoreCase = true)) {
                    return
                }
                if (service.serviceType == SERVICE_TYPE || service.serviceType.contains("_vtransfer")) {
                    resolveService(service)
                }
            }

            override fun onServiceLost(service: NsdServiceInfo) {
                Log.d(TAG, "Service lost: ${service.serviceName}")
                val keyToRemove = deviceMap.keys.find { it.contains(service.serviceName) }
                if (keyToRemove != null) {
                    deviceMap.remove(keyToRemove)
                    _discoveredDevices.value = deviceMap.values.toList()
                }
            }

            override fun onDiscoveryStopped(serviceType: String) {
                Log.d(TAG, "Discovery stopped: $serviceType")
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.e(TAG, "Discovery failed: Error code $errorCode")
                stopDiscovery()
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.e(TAG, "Stop discovery failed: Error code $errorCode")
            }
        }

        try {
            nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to start discovery", e)
        }
    }

    fun stopDiscovery() {
        discoveryListener?.let {
            try {
                nsdManager.stopServiceDiscovery(it)
            } catch (e: Exception) {
                Log.e(TAG, "Error stopping discovery", e)
            }
        }
        discoveryListener = null
        deviceMap.clear()
        _discoveredDevices.value = emptyList()
    }

    private fun resolveService(service: NsdServiceInfo) {
        nsdManager.resolveService(service, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.e(TAG, "Resolve failed: $errorCode")
            }

            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                val host = serviceInfo.host?.hostAddress ?: return
                val port = serviceInfo.port
                val attributes = serviceInfo.attributes

                val name = attributes["name"]?.let { String(it, StandardCharsets.UTF_8) } ?: serviceInfo.serviceName
                val kindStr = attributes["kind"]?.let { String(it, StandardCharsets.UTF_8) } ?: "mac"
                val id = attributes["id"]?.let { String(it, StandardCharsets.UTF_8) } ?: "$host:$port"

                if (id == deviceId || name.equals(deviceName, ignoreCase = true)) return

                val kind = if (kindStr == "mac") DeviceKind.MAC else DeviceKind.ANDROID
                val pv = attributes["pv"]?.let { String(it, StandardCharsets.UTF_8).toIntOrNull() } ?: 1
                val p2 = attributes["p2"]?.let { String(it, StandardCharsets.UTF_8).toIntOrNull() }
                val device = Device(
                    id = id,
                    name = name,
                    kind = kind,
                    protocolVersion = pv,
                    status = DeviceStatus.AVAILABLE,
                    host = host,
                    port = port,
                    v2Port = if (pv >= 2) p2 else null
                )

                deviceMap[id] = device
                _discoveredDevices.value = deviceMap.values.toList()
            }
        })
    }
}
