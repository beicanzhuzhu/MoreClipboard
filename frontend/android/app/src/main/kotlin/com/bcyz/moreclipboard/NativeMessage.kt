package com.bcyz.moreclipboard

import org.json.JSONArray
import org.json.JSONObject

data class NativeMessage(
    val domain: String,
    val action: String,
    val payload: Map<String, Any?> = emptyMap(),
    val binaryData: ByteArray? = null,
) {
    fun toPlatform(): Map<String, Any?> = buildMap {
        put("domain", domain)
        put("action", action)
        put("payload", payload)
        binaryData?.let { put("binary_data", it) }
    }

    companion object {
        fun fromPlatform(raw: Any?): NativeMessage {
            val map = raw as? Map<*, *> ?: error("message must be a map")
            val payload = (map["payload"] as? Map<*, *>)
                ?.entries
                ?.associate { (key, value) -> key.toString() to value }
                ?: emptyMap()
            return NativeMessage(
                domain = map["domain"] as? String ?: "",
                action = map["action"] as? String ?: "",
                payload = payload,
                binaryData = map["binary_data"] as? ByteArray,
            )
        }

        fun connection(action: String, message: String? = null) = NativeMessage(
            domain = "connection",
            action = action,
            payload = message?.let { mapOf("message" to it) } ?: emptyMap(),
        )
    }
}

internal fun JSONObject.toMap(): Map<String, Any?> = keys().asSequence().associateWith { key ->
    jsonValueToPlatform(opt(key))
}

internal fun JSONArray.toListValue(): List<Any?> = (0 until length()).map { index ->
    jsonValueToPlatform(opt(index))
}

private fun jsonValueToPlatform(value: Any?): Any? = when (value) {
    null, JSONObject.NULL -> null
    is JSONObject -> value.toMap()
    is JSONArray -> value.toListValue()
    else -> value
}

internal fun Map<String, Any?>.toJsonObject(): JSONObject = JSONObject().also { json ->
    forEach { (key, value) -> json.put(key, platformValueToJson(value)) }
}

private fun platformValueToJson(value: Any?): Any? = when (value) {
    null -> JSONObject.NULL
    is Map<*, *> -> JSONObject().also { target ->
        value.forEach { (key, child) -> target.put(key.toString(), platformValueToJson(child)) }
    }
    is Iterable<*> -> JSONArray().also { array ->
        value.forEach { array.put(platformValueToJson(it)) }
    }
    is ByteArray -> JSONArray(value.map { it.toInt() and 0xff })
    else -> value
}
