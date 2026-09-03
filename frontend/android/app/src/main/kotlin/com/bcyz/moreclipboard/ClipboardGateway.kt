package com.bcyz.moreclipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.OpenableColumns
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.security.MessageDigest

data class LocalClipboard(
    val payload: Map<String, Any?>,
    val binaryData: ByteArray? = null,
) {
    val contentType: String get() = payload["content_type"] as? String ?: "empty"
    val contentHash: String get() = payload["content_hash"] as? String ?: ""
}

class ClipboardGateway(private val context: Context) {
    private val manager = context.getSystemService(ClipboardManager::class.java)

    fun read(): LocalClipboard {
        val clip = manager.primaryClip ?: return emptyClipboard()
        if (clip.itemCount == 0) return emptyClipboard()

        val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        if (uris.isNotEmpty()) {
            if (uris.size > 1) {
                val values = uris.map(Uri::toString)
                return withHash(
                    LocalClipboard(mapOf(
                        "content_type" to "file",
                        "value" to values.joinToString("\n"),
                        "uris" to values,
                    )),
                )
            }
            return readUri(uris.first())
        }

        val item = clip.getItemAt(0)
        val text = item.text?.toString()
            ?: item.intent?.toUri(0)
            ?: item.coerceToText(context)?.toString().orEmpty()
        if (text.isEmpty()) return emptyClipboard()
        return withHash(LocalClipboard(mapOf("content_type" to "text", "value" to text)))
    }

    fun write(local: LocalClipboard) {
        when (local.contentType) {
            "text" -> manager.setPrimaryClip(
                ClipData.newPlainText("MoreClipboard", local.payload["value"] as? String ?: ""),
            )
            "image", "file", "binary" -> {
                val bytes = local.binaryData ?: error("clipboard binary data is missing")
                val filename = (local.payload["filename"] as? String)
                    ?.takeIf { it.isNotBlank() }
                    ?: when (local.contentType) {
                        "image" -> "clipboard.png"
                        "file" -> "clipboard-file.bin"
                        else -> "clipboard.bin"
                    }
                val mime = when (local.contentType) {
                    "image" -> "image/*"
                    "file" -> "application/octet-stream"
                    else -> "application/octet-stream"
                }
                val uri = ClipboardContentProvider.publish(context, filename, mime, bytes)
                manager.setPrimaryClip(ClipData.newUri(context.contentResolver, filename, uri))
            }
            else -> error("unsupported clipboard type: ${local.contentType}")
        }
    }

    fun addListener(listener: ClipboardManager.OnPrimaryClipChangedListener) {
        manager.addPrimaryClipChangedListener(listener)
    }

    fun removeListener(listener: ClipboardManager.OnPrimaryClipChangedListener) {
        manager.removePrimaryClipChangedListener(listener)
    }

    fun withHash(local: LocalClipboard): LocalClipboard {
        val bytes = local.binaryData ?: when (local.contentType) {
            "file" -> (local.payload["uris"] as? List<*>)?.joinToString("\n").orEmpty().toByteArray()
            else -> (local.payload["value"] as? String).orEmpty().toByteArray()
        }
        val hash = MessageDigest.getInstance("SHA-256")
            .digest(bytes)
            .joinToString("") { "%02x".format(it) }
        return local.copy(payload = local.payload + ("content_hash" to hash))
    }

    private fun readUri(uri: Uri): LocalClipboard {
        val mime = context.contentResolver.getType(uri).orEmpty()
        val filename = displayName(uri)
        val bytes = context.contentResolver.openInputStream(uri)?.use(::readLimited)
            ?: ByteArray(0)
        val contentType = if (mime.startsWith("image/")) "image" else "file"
        return withHash(LocalClipboard(
            payload = mapOf(
                "content_type" to contentType,
                "filename" to filename,
                "value" to (filename ?: "[$contentType bytes=${bytes.size}]"),
                "size" to bytes.size,
                "uris" to listOf(uri.toString()),
            ),
            binaryData = bytes,
        ))
    }

    private fun displayName(uri: Uri): String? {
        var cursor: Cursor? = null
        return try {
            cursor = context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )
            if (cursor?.moveToFirst() == true) cursor?.getString(0) else uri.lastPathSegment
        } catch (_: Exception) {
            uri.lastPathSegment
        } finally {
            cursor?.close()
        }
    }

    private fun emptyClipboard() = withHash(
        LocalClipboard(mapOf("content_type" to "empty", "value" to "")),
    )

    private fun readLimited(input: InputStream): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            if (output.size() + count > MAX_CLIPBOARD_BYTES) {
                error("剪切板对象超过 ${MAX_CLIPBOARD_BYTES / 1024 / 1024} MiB 限制")
            }
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    companion object {
        private const val MAX_CLIPBOARD_BYTES = 100 * 1024 * 1024
    }
}
