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
                    updateActiveTransfer(TransferItem(id, name, incoming, maxOf(total, 1L), done, TransferState.IN_PROGRESS, bytesPerSec,
                        cancellable = true))
                }
            }
            override fun onV2Finished(id: String, name: String, incoming: Boolean, ok: Boolean, message: String?) {
                viewModelScope.launch {
                    val prev = _uiState.value.activeTransfers.firstOrNull { it.id == id }
                    val total = prev?.totalBytes ?: 1L
                    val state = when {
                        ok -> TransferState.COMPLETED
                        message == V2Controller.CANCELLED || message == V2Controller.CANCELLED_BY_OTHER -> TransferState.CANCELLED
                        else -> TransferState.FAILED
                    }
                    completeActiveTransfer(TransferItem(id, name, incoming, total, if (ok) total else (prev?.bytesTransferred ?: 0L),
                        state, 0.0, message = if (message == V2Controller.CANCELLED) null else message))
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

    /** Clears the finished list. Transfers still running stay. */
    fun clearAllTransfers() {
        _uiState.value = _uiState.value.copy(
            activeTransfers = _uiState.value.activeTransfers.filter { it.state == TransferState.IN_PROGRESS },
            transferHistory = emptyList()
        )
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

    /** Bytes already there when a run started (a resume), so speeds count only this run. */
    private val startBytes = HashMap<String, Long>()

    /** Stops a running encrypted transfer; the other device is told and partial files are deleted. */
    fun cancelTransfer(id: String) = v2.cancel(id)

    private fun updateActiveTransfer(raw: TransferItem) {
        val current = _uiState.value.activeTransfers.toMutableList()
        val index = current.indexOfFirst { it.id == raw.id }
        val prev = current.getOrNull(index)
        val now = System.currentTimeMillis()
        var item = raw.copy(startedAtMs = prev?.startedAtMs?.takeIf { it > 0 } ?: now)
        if (item.state == TransferState.IN_PROGRESS) {
            val b0 = startBytes.getOrPut(item.id) { item.bytesTransferred }
            val el = (now - item.startedAtMs) / 1000.0
            if (item.speedBytesPerSec <= 0 && el > 0.5) item = item.copy(speedBytesPerSec = (item.bytesTransferred - b0) / el)
        } else {
            item = stampEnd(item, prev)
        }
        if (index >= 0) {
            current[index] = item
        } else {
            current.add(item)
        }
        _uiState.value = _uiState.value.copy(activeTransfers = current)
    }

    /** The total time and, for a finished one, the average speed over the whole run. */
    private fun stampEnd(raw: TransferItem, prev: TransferItem?): TransferItem {
        if (raw.tookSecs != null) return raw
        val started = prev?.startedAtMs?.takeIf { it > 0 } ?: raw.startedAtMs.takeIf { it > 0 } ?: System.currentTimeMillis()
        val total = maxOf(raw.totalBytes, prev?.totalBytes ?: 0L)
        val took = (System.currentTimeMillis() - started) / 1000.0
        val b0 = startBytes.remove(raw.id) ?: 0L
        val avg = if (raw.state == TransferState.COMPLETED && took > 0) (total - b0) / took else raw.speedBytesPerSec
        return raw.copy(startedAtMs = started, totalBytes = total, tookSecs = took, speedBytesPerSec = avg, cancellable = false,
            bytesTransferred = if (raw.state == TransferState.COMPLETED) total else raw.bytesTransferred)
    }

    private fun completeActiveTransfer(raw: TransferItem) {
        val item = stampEnd(raw, _uiState.value.activeTransfers.firstOrNull { it.id == raw.id })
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
