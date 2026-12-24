package com.vishnu.vtransfer.model

enum class DeviceKind { MAC, ANDROID }

enum class DeviceStatus { AVAILABLE, BUSY, OFFLINE }

data class Device(
    val id: String,
    val name: String,
    val kind: DeviceKind,
    val protocolVersion: Int = 1,
    val capabilities: List<String> = listOf("file-transfer", "folder-transfer", "resume"),
    val status: DeviceStatus = DeviceStatus.AVAILABLE,
    val isTrusted: Boolean = false,
    val lastConnectedEpochMs: Long? = null,
    val host: String? = null,
    val port: Int? = null,
    /** Set when the device advertises protocol v2 (TXT pv=2, p2=port). */
    val v2Port: Int? = null
)

object DeviceMocks {
    val previewMocks = listOf(
        Device(
            id = "preview-mac-1",
            name = "Vishnu's MacBook",
            kind = DeviceKind.MAC,
            status = DeviceStatus.AVAILABLE,
            host = "192.168.1.101",
            port = 52341
        )
    )
}
