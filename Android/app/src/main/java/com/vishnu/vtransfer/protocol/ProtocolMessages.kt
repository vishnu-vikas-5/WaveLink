package com.vishnu.vtransfer.protocol

import org.json.JSONArray
import org.json.JSONObject

data class DeviceInfoPayload(
    val deviceId: String,
    val deviceName: String,
    val deviceType: String, // "mac" or "android"
    val protocolVersion: Int = 1,
    val capabilities: List<String> = listOf("file-transfer", "folder-transfer", "resume")
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("deviceId", deviceId)
        json.put("deviceName", deviceName)
        json.put("deviceType", deviceType)
        json.put("protocolVersion", protocolVersion)
        val capsArr = JSONArray()
        capabilities.forEach { capsArr.put(it) }
        json.put("capabilities", capsArr)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): DeviceInfoPayload {
            val json = JSONObject(jsonStr)
            val caps = mutableListOf<String>()
            val capsArr = json.optJSONArray("capabilities")
            if (capsArr != null) {
                for (i in 0 until capsArr.length()) {
                    caps.add(capsArr.getString(i))
                }
            }
            return DeviceInfoPayload(
                deviceId = json.getString("deviceId"),
                deviceName = json.getString("deviceName"),
                deviceType = json.getString("deviceType"),
                protocolVersion = json.optInt("protocolVersion", 1),
                capabilities = caps
            )
        }
    }
}

data class PairRequestPayload(
    val deviceId: String,
    val pairingPin: String,
    val publicKeyPem: String? = null
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("deviceId", deviceId)
        json.put("pairingPin", pairingPin)
        publicKeyPem?.let { json.put("publicKeyPem", it) }
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): PairRequestPayload {
            val json = JSONObject(jsonStr)
            return PairRequestPayload(
                deviceId = json.getString("deviceId"),
                pairingPin = json.getString("pairingPin"),
                publicKeyPem = json.optString("publicKeyPem", null)
            )
        }
    }
}

data class PairResponsePayload(
    val accepted: Boolean,
    val reason: String? = null
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("accepted", accepted)
        reason?.let { json.put("reason", it) }
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): PairResponsePayload {
            val json = JSONObject(jsonStr)
            return PairResponsePayload(
                accepted = json.getBoolean("accepted"),
                reason = json.optString("reason", null)
            )
        }
    }
}

data class TransferRequestPayload(
    val transferId: String,
    val totalFiles: Int,
    val totalSizeBytes: Long
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("totalFiles", totalFiles)
        json.put("totalSizeBytes", totalSizeBytes)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): TransferRequestPayload {
            val json = JSONObject(jsonStr)
            return TransferRequestPayload(
                transferId = json.getString("transferId"),
                totalFiles = json.getInt("totalFiles"),
                totalSizeBytes = json.getLong("totalSizeBytes")
            )
        }
    }
}

data class TransferResponsePayload(
    val transferId: String,
    val accepted: Boolean,
    val reason: String? = null
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("accepted", accepted)
        reason?.let { json.put("reason", it) }
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): TransferResponsePayload {
            val json = JSONObject(jsonStr)
            return TransferResponsePayload(
                transferId = json.getString("transferId"),
                accepted = json.getBoolean("accepted"),
                reason = json.optString("reason", null)
            )
        }
    }
}

data class FileMetadataPayload(
    val transferId: String,
    val fileId: String,
    val name: String,
    val relativePath: String,
    val totalSizeBytes: Long,
    val chunkSize: Int = 1_048_576,
    val totalChunks: Int,
    val sha256Hash: String,
    val isFolder: Boolean = false
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        json.put("name", name)
        json.put("relativePath", relativePath)
        json.put("totalSizeBytes", totalSizeBytes)
        json.put("chunkSize", chunkSize)
        json.put("totalChunks", totalChunks)
        json.put("sha256Hash", sha256Hash)
        json.put("isFolder", isFolder)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): FileMetadataPayload {
            val json = JSONObject(jsonStr)
            return FileMetadataPayload(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                name = json.getString("name"),
                relativePath = json.getString("relativePath"),
                totalSizeBytes = json.getLong("totalSizeBytes"),
                chunkSize = json.optInt("chunkSize", 1_048_576),
                totalChunks = json.getInt("totalChunks"),
                sha256Hash = json.getString("sha256Hash"),
                isFolder = json.optBoolean("isFolder", false)
            )
        }
    }
}

data class FileChunkHeaderPayload(
    val transferId: String,
    val fileId: String,
    val chunkIndex: Int,
    val offset: Long,
    val chunkSizeBytes: Int,
    val sha256Checksum: String
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        json.put("chunkIndex", chunkIndex)
        json.put("offset", offset)
        json.put("chunkSizeBytes", chunkSizeBytes)
        json.put("sha256Checksum", sha256Checksum)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): FileChunkHeaderPayload {
            val json = JSONObject(jsonStr)
            return FileChunkHeaderPayload(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                chunkIndex = json.getInt("chunkIndex"),
                offset = json.getLong("offset"),
                chunkSizeBytes = json.getInt("chunkSizeBytes"),
                sha256Checksum = json.getString("sha256Checksum")
            )
        }
    }
}

data class ChunkAckPayload(
    val transferId: String,
    val fileId: String,
    val chunkIndex: Int
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        json.put("chunkIndex", chunkIndex)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): ChunkAckPayload {
            val json = JSONObject(jsonStr)
            return ChunkAckPayload(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                chunkIndex = json.getInt("chunkIndex")
            )
        }
    }
}

data class ResumeRequestPayload(
    val transferId: String,
    val fileId: String,
    val receivedChunks: List<Int>
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        val arr = JSONArray()
        receivedChunks.forEach { arr.put(it) }
        json.put("receivedChunks", arr)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): ResumeRequestPayload {
            val json = JSONObject(jsonStr)
            val list = mutableListOf<Int>()
            val arr = json.optJSONArray("receivedChunks")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    list.add(arr.getInt(i))
                }
            }
            return ResumeRequestPayload(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                receivedChunks = list
            )
        }
    }
}

data class ResumeResponsePayload(
    val transferId: String,
    val fileId: String,
    val missingChunks: List<Int>
) {
    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        val arr = JSONArray()
        missingChunks.forEach { arr.put(it) }
        json.put("missingChunks", arr)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): ResumeResponsePayload {
            val json = JSONObject(jsonStr)
            val list = mutableListOf<Int>()
            val arr = json.optJSONArray("missingChunks")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    list.add(arr.getInt(i))
                }
            }
            return ResumeResponsePayload(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                missingChunks = list
            )
        }
    }
}
