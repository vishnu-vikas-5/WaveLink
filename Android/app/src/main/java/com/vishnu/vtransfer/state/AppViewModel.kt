package com.vishnu.vtransfer.state

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.vishnu.vtransfer.model.Device
import com.vishnu.vtransfer.model.DeviceKind
import com.vishnu.vtransfer.model.DeviceStatus
import com.vishnu.vtransfer.model.TransferItem
import com.vishnu.vtransfer.model.TransferState
import com.vishnu.vtransfer.networking.AndroidNsdManager
import com.vishnu.vtransfer.networking.AndroidTransferServer
import com.vishnu.vtransfer.networking.AndroidTransferServerListener
import com.vishnu.vtransfer.networking.AndroidUdpBeacon
import com.vishnu.vtransfer.networking.DeviceNameProvider
import com.vishnu.vtransfer.networking.LocalIPAddress
import com.vishnu.vtransfer.speedtest.SpeedTest
import com.vishnu.vtransfer.speedtest.SpeedTestException
import com.vishnu.vtransfer.speedtest.WifiLinkInfo
import com.vishnu.vtransfer.v2.android.V2Controller
import com.vishnu.vtransfer.v2.android.V2Listener
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import com.vishnu.vtransfer.transfer.AndroidTransferManager
import com.vishnu.vtransfer.transfer.AndroidTransferManagerListener
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

data class MainUiState(
    val localIP: String = "127.0.0.1",
    val isSearching: Boolean = true,
    val nearbyDevices: List<Device> = emptyList(),
    val stagedUris: List<Uri> = emptyList(),
    val activeTransfers: List<TransferItem> = emptyList(),
    val transferHistory: List<TransferItem> = emptyList(),
    val isPairingConnected: Boolean = false,
    val pairStatusMessage: String? = null
)

data class SpeedTestUiState(
    val running: Boolean = false,
    val liveLine: String = "",
    val resultLines: List<String> = emptyList(),
    val error: String? = null,
    val lastReceivedLine: String? = null
)

class AppViewModel(application: Application) : AndroidViewModel(application), AndroidTransferServerListener, AndroidTransferManagerListener {

    private val _uiState = MutableStateFlow(MainUiState())
    val uiState: StateFlow<MainUiState> = _uiState.asStateFlow()

    private val nsdManager = AndroidNsdManager(application)
    private val transferServer = AndroidTransferServer(application)
    private val transferManager = AndroidTransferManager(application)
    private val udpBeacon = AndroidUdpBeacon(application)
    private val speedTestReceiver = SpeedTest()

    /** Protocol v2 (TLS, resume, verification). v1 stays available for older apps. */
    val v2 = V2Controller(
        application,
        deviceId = android.provider.Settings.Secure.getString(application.contentResolver, android.provider.Settings.Secure.ANDROID_ID) ?: "android",
        deviceName = DeviceNameProvider.getDeviceName(application)
    )

    private val _speedTest = MutableStateFlow(SpeedTestUiState())
    val speedTest: StateFlow<SpeedTestUiState> = _speedTest.asStateFlow()

    init {
        v2.listener = object : V2Listener {
            override fun onV2Progress(id: String, name: String, incoming: Boolean, done: Long, total: Long, bytesPerSec: Double) {
                viewModelScope.launch {
                    updateActiveTransfer(TransferItem(id, name, incoming, maxOf(total, 1L), done, TransferState.IN_PROGRESS, bytesPerSec))
                }
            }
            override fun onV2Finished(id: String, name: String, incoming: Boolean, ok: Boolean, message: String?) {
                viewModelScope.launch {
                    val prev = _uiState.value.activeTransfers.firstOrNull { it.id == id }
                    val total = prev?.totalBytes ?: 1L
                    completeActiveTransfer(TransferItem(id, name, incoming, total, if (ok) total else (prev?.bytesTransferred ?: 0L),
                        if (ok) TransferState.COMPLETED else TransferState.FAILED, 0.0))
                }
            }
        }
        v2.start()
        speedTestReceiver.startReceiver { result ->
            _speedTest.value = _speedTest.value.copy(
                lastReceivedLine = "Last test received by this phone: %.1f MB/s. %s".format(
                    java.util.Locale.US, result.megabytesPerSecond, result.verdict
                )
            )
        }

        transferServer.listener = this
        transferManager.listener = this

        refreshNetwork()
        nsdManager.startAdvertising()
        nsdManager.startDiscovery()
        transferServer.start()

        val devName = DeviceNameProvider.getDeviceName(application)
        val ip = LocalIPAddress.getLocalIP()
        udpBeacon.start(devName, ip)

        viewModelScope.launch {
            nsdManager.discoveredDevices.collect { devices ->
                val manual = _uiState.value.nearbyDevices.filter { manualDev -> devices.none { it.id == manualDev.id } }
                _uiState.value = _uiState.value.copy(nearbyDevices = manual + devices)
            }
        }
    }

    fun refreshNetwork() {
        val ip = LocalIPAddress.getLocalIP()
        _uiState.value = _uiState.value.copy(localIP = ip)
        nsdManager.stopAdvertising()
        nsdManager.stopDiscovery()
        udpBeacon.stop()

        nsdManager.startAdvertising()
        nsdManager.startDiscovery()

        val devName = DeviceNameProvider.getDeviceName(getApplication())
        udpBeacon.start(devName, ip)
    }

    fun addManualDevice(ip: String): Device {
        val dev = Device(
            id = ip,
            name = "Mac ($ip)",
            kind = DeviceKind.MAC,
            status = DeviceStatus.AVAILABLE,
            host = ip,
            port = 52341
        )
        _uiState.value = _uiState.value.copy(
            nearbyDevices = _uiState.value.nearbyDevices.filter { it.id != dev.id } + dev
        )
        return dev
    }

    fun parseScannedQr(qrCode: String) {
        if (qrCode.startsWith("AETHERLINK:HOST=")) {
            val parts = qrCode.removePrefix("AETHERLINK:HOST=").split(";PORT=")
            if (parts.isNotEmpty()) {
                val ip = parts[0]
                val dev = addManualDevice(ip)
                if (_uiState.value.stagedUris.isNotEmpty()) {
                    sendStagedFilesTo(dev)
                }
            }
        }
    }

    fun onFilesSelected(uris: List<Uri>) {
        _uiState.value = _uiState.value.copy(stagedUris = uris)
    }

    fun clearStagedFiles() {
        _uiState.value = _uiState.value.copy(stagedUris = emptyList())
    }

    fun clearAllTransfers() {
        _uiState.value = _uiState.value.copy(activeTransfers = emptyList(), transferHistory = emptyList())
    }

    fun sendStagedFilesTo(device: Device) {
        val uris = _uiState.value.stagedUris
        if (uris.isEmpty() || device.host == null) return

        val host = device.host!!
        _uiState.value = _uiState.value.copy(stagedUris = emptyList())
        viewModelScope.launch(Dispatchers.IO) {
            // v2 first (encrypted, verified, resumable); fall back to v1 for older apps.
            val handled = v2.trySendV2(uris, host, device.v2Port, device.name)
            if (!handled) {
                transferManager.sendFiles(uris = uris, host = host, port = device.port ?: 52341, deviceName = device.name)
            }
        }
    }

    // MARK: - Server Listener
    override fun onTransferRequested(transferId: String, peerName: String, totalFiles: Int, totalSizeBytes: Long, onResponse: (Boolean) -> Unit) {
        onResponse(true)
    }

    override fun onTransferProgress(transferId: String, fileName: String, bytesTransferred: Long, totalBytes: Long, speedBytesPerSec: Double) {
        val item = TransferItem(
            id = transferId,
            fileName = fileName,
            isIncoming = true,
            totalBytes = maxOf(totalBytes, 1024),
            bytesTransferred = bytesTransferred,
            state = TransferState.IN_PROGRESS,
            speedBytesPerSec = speedBytesPerSec
        )
        updateActiveTransfer(item)
    }

    override fun onTransferCompleted(transferId: String, fileName: String, filePath: String) {
        val item = TransferItem(
            id = transferId,
            fileName = fileName,
            isIncoming = true,
            totalBytes = 1024,
            bytesTransferred = 1024,
            state = TransferState.COMPLETED
        )
        completeActiveTransfer(item)
    }

    override fun onTransferFailed(transferId: String, error: String) {
        val item = TransferItem(
            id = transferId,
            fileName = "Failed: $error",
            isIncoming = true,
            totalBytes = 1024,
            bytesTransferred = 0,
            state = TransferState.FAILED
        )
        updateActiveTransfer(item)
    }

    // MARK: - Manager Listener
    override fun onSendProgress(transferItem: TransferItem) {
        updateActiveTransfer(transferItem)
    }

    override fun onSendCompleted(transferItem: TransferItem) {
        completeActiveTransfer(transferItem)
    }

    override fun onSendFailed(transferItem: TransferItem, error: String) {
        updateActiveTransfer(transferItem)
    }

    private fun updateActiveTransfer(item: TransferItem) {
        val current = _uiState.value.activeTransfers.toMutableList()
        val index = current.indexOfFirst { it.id == item.id }
        if (index >= 0) {
            current[index] = item
        } else {
            current.add(item)
        }
        _uiState.value = _uiState.value.copy(activeTransfers = current)
    }

    private fun completeActiveTransfer(item: TransferItem) {
        val active = _uiState.value.activeTransfers.filter { it.id != item.id }
        val history = listOf(item) + _uiState.value.transferHistory
        _uiState.value = _uiState.value.copy(activeTransfers = active, transferHistory = history)
    }

    /** Speed test mode: 30 s of generated data to [host], no disk read. */
    fun runSpeedTest(host: String) {
        if (_speedTest.value.running) return
        _speedTest.value = _speedTest.value.copy(running = true, liveLine = "Starting…", resultLines = emptyList(), error = null)
        viewModelScope.launch {
            val link = WifiLinkInfo.current(getApplication())
            try {
                val result = withContext(Dispatchers.IO) {
                    SpeedTest.run(host, 30) { elapsed, mbps ->
                        _speedTest.value = _speedTest.value.copy(
                            liveLine = "%.0f s: sending at %.1f MB/s".format(java.util.Locale.US, elapsed, mbps)
                        )
                    }
                }
                _speedTest.value = _speedTest.value.copy(
                    running = false,
                    liveLine = "",
                    resultLines = listOf(
                        "Measured: %.1f MB/s (%.0f Mbps), counted by the receiving device.".format(
                            java.util.Locale.US, result.megabytesPerSecond, result.megabytesPerSecond * 8
                        ),
                        result.verdict,
                        if (result.meets10MinuteGoal) "10-minute goal: met." else "10-minute goal: not met.",
                        "This phone: ${link.summary}."
                    )
                )
            } catch (e: SpeedTestException) {
                _speedTest.value = _speedTest.value.copy(running = false, liveLine = "", error = e.message)
            }
        }
    }

    override fun onCleared() {
        v2.stop()
        speedTestReceiver.stopReceiver()
        super.onCleared()
    }
}
