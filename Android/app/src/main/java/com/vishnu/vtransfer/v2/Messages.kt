package com.vishnu.vtransfer.v2

import org.json.JSONArray
import org.json.JSONObject

/** v2 JSON control messages. Field names match /protocol/protocol-v2.md and the Rust core. */
data class Hello(
    val deviceId: String,
    val deviceName: String,
    val deviceType: String,
    val protocolVersion: Int = 2,
    val capabilities: List<String> = listOf("resume"),
    val maxChunk: Int = 4 * 1024 * 1024,
    val maxConnections: Int = 1,
    val paired: Boolean? = null
) {
    fun toJson(): ByteArray = JSONObject().apply {
        put("deviceId", deviceId); put("deviceName", deviceName); put("deviceType", deviceType)
        put("protocolVersion", protocolVersion); put("capabilities", JSONArray(capabilities))
        put("maxChunk", maxChunk); put("maxConnections", maxConnections)
        paired?.let { put("paired", it) }
    }.toString().toByteArray(Charsets.UTF_8)

    companion object {
        fun parse(b: ByteArray): Hello {
            val o = JSONObject(String(b, Charsets.UTF_8))
            val caps = o.optJSONArray("capabilities")
            return Hello(
                o.getString("deviceId"), o.getString("deviceName"), o.getString("deviceType"),
                o.getInt("protocolVersion"),
                (0 until (caps?.length() ?: 0)).map { caps!!.getString(it) },
                o.optInt("maxChunk", 4 * 1024 * 1024), o.optInt("maxConnections", 1),
                if (o.has("paired")) o.getBoolean("paired") else null
            )
        }
    }
}

data class OfferFile(val index: Int, val name: String, val size: Long, val modified: Long)

data class Offer(val transferId: String, val chunkSize: Int, val files: List<OfferFile>, val totalSize: Long) {
    fun toJson(): ByteArray = JSONObject().apply {
        put("transferId", transferId); put("chunkSize", chunkSize); put("totalSize", totalSize)
        put("files", JSONArray().apply {
            files.forEach { f -> put(JSONObject().put("index", f.index).put("name", f.name).put("size", f.size).put("modified", f.modified)) }
        })
    }.toString().toByteArray(Charsets.UTF_8)

    companion object {
        fun parse(b: ByteArray): Offer {
            val o = JSONObject(String(b, Charsets.UTF_8))
            val fa = o.getJSONArray("files")
            val files = (0 until fa.length()).map {
                val f = fa.getJSONObject(it)
                OfferFile(f.getInt("index"), f.getString("name"), f.getLong("size"), f.getLong("modified"))
            }
            return Offer(o.getString("transferId"), o.getInt("chunkSize"), files, o.getLong("totalSize"))
        }
    }
}

data class OfferResp(
    val transferId: String,
    val accepted: Boolean,
    val reason: String? = null,
    val files: Map<Int, List<LongArray>> = emptyMap(),
    val neededBytes: Long? = null,
    val freeBytes: Long? = null
) {
    fun toJson(): ByteArray = JSONObject().apply {
        put("transferId", transferId); put("accepted", accepted)
        reason?.let { put("reason", it) }
        neededBytes?.let { put("neededBytes", it) }
        freeBytes?.let { put("freeBytes", it) }
        put("files", JSONArray().apply {
            files.forEach { (idx, ranges) -> put(JSONObject().put("index", idx).put("missing", rangesJson(ranges))) }
        })
    }.toString().toByteArray(Charsets.UTF_8)

    companion object {
        fun parse(b: ByteArray): OfferResp {
            val o = JSONObject(String(b, Charsets.UTF_8))
            val fa = o.optJSONArray("files") ?: JSONArray()
            val files = (0 until fa.length()).associate {
                val f = fa.getJSONObject(it)
                f.getInt("index") to parseRanges(f.optJSONArray("missing"))
            }
            return OfferResp(
                o.getString("transferId"), o.getBoolean("accepted"),
                if (o.has("reason")) o.getString("reason") else null, files,
                if (o.has("neededBytes")) o.getLong("neededBytes") else null,
                if (o.has("freeBytes")) o.getLong("freeBytes") else null
            )
        }
    }
}

fun rangesJson(r: List<LongArray>) = JSONArray().apply { r.forEach { put(JSONArray().put(it[0]).put(it[1])) } }

fun parseRanges(a: JSONArray?): List<LongArray> =
    if (a == null) emptyList() else (0 until a.length()).map { val p = a.getJSONArray(it); longArrayOf(p.getLong(0), p.getLong(1)) }

fun json(vararg kv: Pair<String, Any?>): ByteArray =
    JSONObject().apply { kv.forEach { (k, v) -> if (v != null) put(k, v) } }.toString().toByteArray(Charsets.UTF_8)

fun parseJson(b: ByteArray) = JSONObject(String(b, Charsets.UTF_8))
