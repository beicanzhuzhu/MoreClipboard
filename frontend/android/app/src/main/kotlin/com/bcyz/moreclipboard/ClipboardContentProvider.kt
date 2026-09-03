package com.bcyz.moreclipboard

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File

class ClipboardContentProvider : ContentProvider() {
    override fun onCreate() = true

    override fun getType(uri: Uri): String? = context
        ?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        ?.getString(uri.lastPathSegment, "application/octet-stream")

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        require(mode == "r") { "clipboard content is read-only" }
        val root = File(requireNotNull(context).cacheDir, DIRECTORY).canonicalFile
        val file = File(root, requireNotNull(uri.lastPathSegment)).canonicalFile
        require(file.parentFile == root) { "invalid clipboard path" }
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val name = uri.lastPathSegment.orEmpty()
        val file = File(requireNotNull(context).cacheDir, "$DIRECTORY/$name")
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply {
            addRow(columns.map {
                when (it) {
                    OpenableColumns.DISPLAY_NAME -> name
                    OpenableColumns.SIZE -> file.length()
                    else -> null
                }
            })
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ) = 0

    companion object {
        private const val AUTHORITY = "com.bcyz.moreclipboard.clipboard"
        private const val DIRECTORY = "clipboard-provider"
        private const val PREFS = "clipboard-provider-types"

        fun publish(context: Context, filename: String, mime: String, bytes: ByteArray): Uri {
            val safeName = filename.replace(Regex("[^A-Za-z0-9._-]"), "_")
                .take(100)
                .ifBlank { "clipboard.bin" }
            val root = File(context.cacheDir, DIRECTORY).also { it.mkdirs() }
            val file = File(root, "${System.currentTimeMillis()}-$safeName")
            file.writeBytes(bytes)
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(file.name, mime).apply()
            return Uri.Builder().scheme("content").authority(AUTHORITY)
                .appendPath(file.name).build()
        }
    }
}
