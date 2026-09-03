package com.bcyz.moreclipboard

import org.json.JSONObject

data class CloudUser(val id: Long, val username: String) {
    fun toMap(): Map<String, Any?> = mapOf("id" to id, "username" to username)

    companion object {
        fun fromJson(json: JSONObject) = CloudUser(
            id = json.optLong("id"),
            username = json.optString("username"),
        )
    }
}

data class CloudSession(
    val accessToken: String,
    val refreshToken: String,
    val expiresIn: Long,
    val expiresAt: Long,
    val user: CloudUser,
) {
    fun toJson() = JSONObject()
        .put("access_token", accessToken)
        .put("refresh_token", refreshToken)
        .put("expires_in", expiresIn)
        .put("expires_at", expiresAt)
        .put("user", JSONObject(user.toMap()))

    companion object {
        fun fromServer(json: JSONObject): CloudSession {
            val expiresIn = json.optLong("expires_in")
            return CloudSession(
                accessToken = json.getString("access_token"),
                refreshToken = json.getString("refresh_token"),
                expiresIn = expiresIn,
                expiresAt = System.currentTimeMillis() / 1000 + expiresIn,
                user = CloudUser.fromJson(json.getJSONObject("user")),
            )
        }

        fun fromStorage(json: JSONObject) = CloudSession(
            accessToken = json.getString("access_token"),
            refreshToken = json.getString("refresh_token"),
            expiresIn = json.optLong("expires_in"),
            expiresAt = json.optLong("expires_at"),
            user = CloudUser.fromJson(json.getJSONObject("user")),
        )
    }
}

data class CloudItem(
    val id: Long,
    val ownerId: Long,
    val contentType: String,
    val filename: String?,
    val objectHash: String?,
    val contentHash: String?,
    val byteSize: Long,
    val previewText: String?,
    val summary: String?,
    val createdAt: String,
) {
    val stableHash: String
        get() = contentHash?.takeIf { it.isNotBlank() }
            ?: objectHash?.takeIf { it.isNotBlank() }
            ?: "item:$id"

    fun historyMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "content_hash" to stableHash,
        "content_type" to contentType,
        "storage_kind" to if (contentType == "text") "inline" else "object",
        "created_at" to parseTimestamp(createdAt),
        "content" to (previewText ?: summary ?: filename ?: objectHash),
        "object_path" to null,
        "thumbnail_path" to null,
    )

    companion object {
        fun fromJson(json: JSONObject) = CloudItem(
            id = json.optLong("id"),
            ownerId = json.optLong("owner_id"),
            contentType = json.optString("content_type", "empty"),
            filename = json.optNullableString("filename"),
            objectHash = json.optNullableString("object_hash"),
            contentHash = json.optNullableString("content_hash"),
            byteSize = json.optLong("byte_size"),
            previewText = json.optNullableString("preview_text"),
            summary = json.optNullableString("summary"),
            createdAt = json.optString("created_at"),
        )
    }
}

private fun JSONObject.optNullableString(key: String): String? =
    if (isNull(key)) null else optString(key).takeIf { it.isNotEmpty() }

private fun parseTimestamp(value: String): Long {
    val patterns = listOf("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", "yyyy-MM-dd'T'HH:mm:ssXXX")
    for (pattern in patterns) {
        try {
            return java.text.SimpleDateFormat(pattern, java.util.Locale.US).parse(value)?.time
                ?: System.currentTimeMillis()
        } catch (_: Exception) {
            // Try the next RFC 3339 variant.
        }
    }
    return System.currentTimeMillis()
}
