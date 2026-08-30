package com.vishnu.vtransfer.storage

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class PersistedTransferSession(
    val transferId: String,
    val fileId: String,
    val name: String,
    val relativePath: String,
    val totalSizeBytes: Long,
    val totalChunks: Int,
    val sha256Hash: String,
    val completedChunks: MutableSet<Int> = mutableSetOf(),
    var lastUpdatedEpochMs: Long = System.currentTimeMillis()
) {
    val isComplete: Boolean get() = completedChunks.size == totalChunks

    fun toJson(): String {
        val json = JSONObject()
        json.put("transferId", transferId)
        json.put("fileId", fileId)
        json.put("name", name)
        json.put("relativePath", relativePath)
        json.put("totalSizeBytes", totalSizeBytes)
        json.put("totalChunks", totalChunks)
        json.put("sha256Hash", sha256Hash)
        json.put("lastUpdatedEpochMs", lastUpdatedEpochMs)
        val arr = JSONArray()
        completedChunks.forEach { arr.put(it) }
        json.put("completedChunks", arr)
        return json.toString()
    }

    companion object {
        fun fromJson(jsonStr: String): PersistedTransferSession {
            val json = JSONObject(jsonStr)
            val chunks = mutableSetOf<Int>()
            val arr = json.optJSONArray("completedChunks")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    chunks.add(arr.getInt(i))
                }
            }
            return PersistedTransferSession(
                transferId = json.getString("transferId"),
                fileId = json.getString("fileId"),
                name = json.getString("name"),
                relativePath = json.getString("relativePath"),
                totalSizeBytes = json.getLong("totalSizeBytes"),
                totalChunks = json.getInt("totalChunks"),
                sha256Hash = json.getString("sha256Hash"),
                completedChunks = chunks,
                lastUpdatedEpochMs = json.optLong("lastUpdatedEpochMs", System.currentTimeMillis())
            )
        }
    }
}

class TransferSessionStore(private val context: Context) {
    private val sessionsDir: File by lazy {
        File(context.filesDir, "sessions").apply { if (!exists()) mkdirs() }
    }

    private fun getSessionFile(transferId: String, fileId: String): File {
        return File(sessionsDir, "${transferId}_${fileId}.json")
    }

    fun saveSession(session: PersistedTransferSession) {
        val file = getSessionFile(session.transferId, session.fileId)
        file.writeText(session.toJson())
    }

    fun loadSession(transferId: String, fileId: String): PersistedTransferSession? {
        val file = getSessionFile(transferId, fileId)
        if (!file.exists()) return null
        return try {
            PersistedTransferSession.fromJson(file.readText())
        } catch (e: Exception) {
            null
        }
    }

    fun markChunkCompleted(transferId: String, fileId: String, chunkIndex: Int, totalChunks: Int, name: String, relativePath: String, totalSizeBytes: Long, sha256Hash: String) {
        val session = loadSession(transferId, fileId) ?: PersistedTransferSession(
            transferId = transferId,
            fileId = fileId,
            name = name,
            relativePath = relativePath,
            totalSizeBytes = totalSizeBytes,
            totalChunks = totalChunks,
            sha256Hash = sha256Hash
        )
        session.completedChunks.add(chunkIndex)
        session.lastUpdatedEpochMs = System.currentTimeMillis()
        saveSession(session)
    }

    fun getMissingChunks(transferId: String, fileId: String, totalChunks: Int): List<Int> {
        val session = loadSession(transferId, fileId) ?: return (0 until totalChunks).toList()
        return (0 until totalChunks).filter { !session.completedChunks.contains(it) }
    }

    fun removeSession(transferId: String, fileId: String) {
        val file = getSessionFile(transferId, fileId)
        if (file.exists()) file.delete()
    }
}
