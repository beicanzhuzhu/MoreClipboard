package com.bcyz.moreclipboard

import org.json.JSONObject
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.util.UUID

class CloudClient {
    @Volatile
    private var eventConnection: HttpURLConnection? = null

    fun register(baseUrl: String, username: String, password: String) {
        json("POST", baseUrl, "/auth/register", body = mapOf(
            "username" to username,
            "password" to password,
        ))
    }

    fun login(baseUrl: String, username: String, password: String, deviceId: String) =
        CloudSession.fromServer(json("POST", baseUrl, "/auth/login", body = mapOf(
            "username" to username,
            "password" to password,
            "device_id" to deviceId,
        )))

    fun refresh(baseUrl: String, refreshToken: String) = CloudSession.fromServer(
        json("POST", baseUrl, "/auth/refresh", body = mapOf("refresh_token" to refreshToken)),
    )

    fun logout(baseUrl: String, accessToken: String, refreshToken: String) {
        json(
            "POST",
            baseUrl,
            "/auth/logout",
            accessToken,
            mapOf("refresh_token" to refreshToken),
        )
    }

    fun current(baseUrl: String, token: String): CloudItem? {
        val raw = json("GET", baseUrl, "/clipboard/current", token).opt("item")
        return if (raw is JSONObject) CloudItem.fromJson(raw) else null
    }

    fun history(baseUrl: String, token: String): List<CloudItem> {
        val array = json(
            "GET",
            baseUrl,
            "/clipboard/history",
            token,
            query = mapOf("all" to "true"),
        ).optJSONArray("items") ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optJSONObject(index)?.let(CloudItem::fromJson)
        }
    }

    fun setCurrentText(baseUrl: String, token: String, text: String): CloudItem {
        val response = json("POST", baseUrl, "/clipboard/current", token, mapOf(
            "content_type" to "text",
            "text_content" to text,
            "summary" to text.take(120),
        ))
        return CloudItem.fromJson(response.getJSONObject("item"))
    }

    fun uploadCurrentBytes(
        baseUrl: String,
        token: String,
        contentType: String,
        filename: String?,
        summary: String?,
        bytes: ByteArray,
    ): CloudItem {
        val boundary = "MoreClipboard-${UUID.randomUUID()}"
        val connection = open(baseUrl, "/clipboard/current/upload", "POST", token)
        connection.doOutput = true
        connection.setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        connection.outputStream.use { output ->
            fun line(value: String = "") {
                output.write(value.toByteArray(StandardCharsets.UTF_8))
                output.write("\r\n".toByteArray())
            }
            line("--$boundary")
            line("Content-Disposition: form-data; name=\"metadata\"")
            line("Content-Type: application/json; charset=utf-8")
            line()
            line(JSONObject().put("content_type", contentType)
                .put("filename", filename ?: JSONObject.NULL)
                .put("summary", summary ?: JSONObject.NULL).toString())
            line("--$boundary")
            line("Content-Disposition: form-data; name=\"file\"; filename=\"${filename ?: "clipboard.bin"}\"")
            line("Content-Type: application/octet-stream")
            line()
            output.write(bytes)
            line()
            line("--$boundary--")
        }
        val response = readJson(connection)
        return CloudItem.fromJson(response.getJSONObject("item"))
    }

    fun download(baseUrl: String, token: String, path: String): ByteArray {
        val connection = open(baseUrl, path, "GET", token)
        return try {
            readBytes(connection)
        } finally {
            connection.disconnect()
        }
    }

    fun socialGet(baseUrl: String, token: String, path: String, key: String): List<Any?> =
        json("GET", baseUrl, path, token).optJSONArray(key)?.toListValue() ?: emptyList()

    fun searchUsers(baseUrl: String, token: String, query: String): List<Any?> =
        json(
            "GET",
            baseUrl,
            "/users/search",
            token,
            query = mapOf("q" to query),
        ).optJSONArray("users")?.toListValue() ?: emptyList()

    fun socialPost(
        baseUrl: String,
        token: String,
        path: String,
        body: Map<String, Any?>? = null,
    ) {
        json("POST", baseUrl, path, token, body)
    }

    fun streamEvents(baseUrl: String, token: String, onEvent: (JSONObject) -> Unit) {
        val connection = open(baseUrl, "/events", "GET", token).also {
            it.readTimeout = 90_000
            it.setRequestProperty("Accept", "text/event-stream")
            eventConnection = it
        }
        try {
            ensureSuccess(connection)
            BufferedReader(connection.inputStream.reader(StandardCharsets.UTF_8)).use { reader ->
                val data = StringBuilder()
                while (!Thread.currentThread().isInterrupted) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) {
                        if (data.isNotEmpty()) {
                            onEvent(JSONObject(data.toString().trim()))
                            data.setLength(0)
                        }
                    } else if (line.startsWith("data:")) {
                        data.append(line.removePrefix("data:").trimStart()).append('\n')
                    }
                }
            }
        } finally {
            eventConnection = null
            connection.disconnect()
        }
    }

    fun closeEventStream() {
        eventConnection?.disconnect()
        eventConnection = null
    }

    private fun json(
        method: String,
        baseUrl: String,
        path: String,
        accessToken: String? = null,
        body: Map<String, Any?>? = null,
        query: Map<String, String>? = null,
    ): JSONObject {
        val connection = open(baseUrl, path, method, accessToken, query)
        if (body != null) {
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            connection.outputStream.use {
                it.write(body.toJsonObject().toString().toByteArray(StandardCharsets.UTF_8))
            }
        }
        return readJson(connection)
    }

    private fun open(
        baseUrl: String,
        path: String,
        method: String,
        accessToken: String? = null,
        query: Map<String, String>? = null,
    ): HttpURLConnection {
        val base = baseUrl.trimEnd('/')
        val queryString = query?.entries?.joinToString("&") {
            "${URLEncoder.encode(it.key, "UTF-8") }=${URLEncoder.encode(it.value, "UTF-8") }"
        }
        val url = URI("$base${if (path.startsWith('/')) path else "/$path"}${queryString?.let { "?$it" } ?: ""}").toURL()
        return (url.openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = 30_000
            setRequestProperty("Accept", "application/json")
            accessToken?.let { setRequestProperty("Authorization", "Bearer $it") }
        }
    }

    private fun readJson(connection: HttpURLConnection): JSONObject = try {
        val bytes = readBytes(connection)
        if (bytes.isEmpty()) JSONObject() else JSONObject(String(bytes, StandardCharsets.UTF_8))
    } finally {
        connection.disconnect()
    }

    private fun readBytes(connection: HttpURLConnection): ByteArray {
        ensureSuccess(connection)
        return connection.inputStream.use { it.readAll() }
    }

    private fun ensureSuccess(connection: HttpURLConnection) {
        val status = connection.responseCode
        if (status in 200..299) return
        val text = connection.errorStream?.use { it.readAll() }
            ?.let { String(it, StandardCharsets.UTF_8) }.orEmpty()
        val message = runCatching { JSONObject(text).optString("message") }.getOrNull()
            ?.takeIf { it.isNotBlank() } ?: "HTTP $status"
        throw IllegalStateException(message)
    }

    private fun InputStream.readAll(): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val count = read(buffer)
            if (count < 0) break
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }
}
