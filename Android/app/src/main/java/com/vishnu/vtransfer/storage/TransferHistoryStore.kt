package com.vishnu.vtransfer.storage

import android.content.Context
import com.vishnu.vtransfer.model.Device
import org.json.JSONArray
import org.json.JSONObject

data class HistoryRecord(
    val id: String,
    val fileName: String,
    val isOutgoing: Boolean,
    val peerName: String,
    val totalBytes: Long,
    val isSuccess: Boolean,
    val timestampMs: Long = System.currentTimeMillis()
)

class TransferHistoryStore(private val context: Context) {
    private val prefs = context.getSharedPreferences("aetherlink_prefs", Context.MODE_PRIVATE)

    fun getHistory(): List<HistoryRecord> {
        val jsonStr = prefs.getString("history_records", "[]") ?: "[]"
        val list = mutableListOf<HistoryRecord>()
        try {
            val arr = JSONArray(jsonStr)
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                list.add(
                    HistoryRecord(
                        id = obj.getString("id"),
                        fileName = obj.getString("fileName"),
                        isOutgoing = obj.getBoolean("isOutgoing"),
                        peerName = obj.getString("peerName"),
                        totalBytes = obj.getLong("totalBytes"),
                        isSuccess = obj.getBoolean("isSuccess"),
                        timestampMs = obj.optLong("timestampMs", System.currentTimeMillis())
                    )
                )
            }
        } catch (_: Exception) {}
        return list
    }

    fun addRecord(record: HistoryRecord) {
        val current = getHistory().toMutableList()
        current.add(0, record)
        val arr = JSONArray()
        current.take(50).forEach { item ->
            val obj = JSONObject()
            obj.put("id", item.id)
            obj.put("fileName", item.fileName)
            obj.put("isOutgoing", item.isOutgoing)
            obj.put("peerName", item.peerName)
            obj.put("totalBytes", item.totalBytes)
            obj.put("isSuccess", item.isSuccess)
            obj.put("timestampMs", item.timestampMs)
            arr.put(obj)
        }
        prefs.edit().putString("history_records", arr.toString()).apply()
    }

    fun clearHistory() {
        prefs.edit().remove("history_records").apply()
    }
}
