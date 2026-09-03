package com.bcyz.moreclipboard

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

class ClipboardStore(context: Context, private val state: AndroidStateStore) :
    SQLiteOpenHelper(context, "more_clipboard_native.db", null, 2) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE clipboard_records (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                content_hash TEXT NOT NULL,
                content_type TEXT NOT NULL,
                content TEXT,
                filename TEXT,
                binary_data BLOB,
                created_at INTEGER NOT NULL
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX idx_clipboard_hash ON clipboard_records(content_hash)")
        db.execSQL("""
            CREATE TABLE pending_uploads (
                content_hash TEXT PRIMARY KEY,
                content_type TEXT NOT NULL,
                content TEXT,
                filename TEXT,
                uris TEXT,
                binary_data BLOB,
                created_at INTEGER NOT NULL
            )
        """.trimIndent())
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) {
            db.execSQL("""
                CREATE TABLE IF NOT EXISTS pending_uploads (
                    content_hash TEXT PRIMARY KEY,
                    content_type TEXT NOT NULL,
                    content TEXT,
                    filename TEXT,
                    uris TEXT,
                    binary_data BLOB,
                    created_at INTEGER NOT NULL
                )
            """.trimIndent())
        }
    }

    fun persistIfChanged(local: LocalClipboard): Long? {
        if (state.lastLocalHash == local.contentHash) return null
        val values = ContentValues().apply {
            put("content_hash", local.contentHash)
            put("content_type", local.contentType)
            put("content", local.payload["value"] as? String)
            put("filename", local.payload["filename"] as? String)
            put("binary_data", local.binaryData)
            put("created_at", System.currentTimeMillis())
        }
        val id = writableDatabase.insertOrThrow("clipboard_records", null, values)
        state.lastLocalHash = local.contentHash
        return id
    }

    fun loadByHash(hash: String): LocalClipboard? {
        readableDatabase.query(
            "clipboard_records",
            arrayOf("content_hash", "content_type", "content", "filename", "binary_data"),
            "content_hash = ?",
            arrayOf(hash),
            null,
            null,
            "id DESC",
            "1",
        ).use { cursor ->
            if (!cursor.moveToFirst()) return null
            val type = cursor.getString(1)
            val binary = if (cursor.isNull(4)) null else cursor.getBlob(4)
            return LocalClipboard(
                payload = mapOf(
                    "content_hash" to cursor.getString(0),
                    "content_type" to type,
                    "value" to (cursor.getString(2) ?: ""),
                    "filename" to cursor.getString(3),
                    "size" to (binary?.size ?: cursor.getString(2)?.toByteArray()?.size ?: 0),
                ),
                binaryData = binary,
            )
        }
    }

    fun recent(limit: Int): List<Map<String, Any?>> {
        val records = mutableListOf<Map<String, Any?>>()
        readableDatabase.query(
            "clipboard_records",
            arrayOf("id", "content_hash", "content_type", "content", "filename", "binary_data", "created_at"),
            null,
            null,
            null,
            null,
            "id DESC",
            limit.toString(),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val type = cursor.getString(2)
                records += mapOf(
                    "id" to cursor.getLong(0),
                    "content_hash" to cursor.getString(1),
                    "content_type" to type,
                    "storage_kind" to if (type == "text" || type == "file") "inline" else "object",
                    "content" to (cursor.getString(3) ?: cursor.getString(4)),
                    "object_path" to null,
                    "thumbnail_path" to null,
                    "created_at" to cursor.getLong(6),
                )
            }
        }
        return records
    }

    fun historyBinary(id: Long): ByteArray? {
        readableDatabase.query(
            "clipboard_records",
            arrayOf("binary_data"),
            "id = ?",
            arrayOf(id.toString()),
            null,
            null,
            null,
            "1",
        ).use { cursor ->
            if (!cursor.moveToFirst() || cursor.isNull(0)) return null
            return cursor.getBlob(0)
        }
    }

    fun enqueueUpload(local: LocalClipboard) {
        val values = ContentValues().apply {
            put("content_hash", local.contentHash)
            put("content_type", local.contentType)
            put("content", local.payload["value"] as? String)
            put("filename", local.payload["filename"] as? String)
            put("uris", (local.payload["uris"] as? List<*>)?.joinToString("\n"))
            put("binary_data", local.binaryData)
            put("created_at", System.currentTimeMillis())
        }
        writableDatabase.insertWithOnConflict(
            "pending_uploads",
            null,
            values,
            SQLiteDatabase.CONFLICT_REPLACE,
        )
    }

    fun pendingUploads(limit: Int = 20): List<LocalClipboard> {
        val pending = mutableListOf<LocalClipboard>()
        readableDatabase.query(
            "pending_uploads",
            arrayOf("content_hash", "content_type", "content", "filename", "uris", "binary_data"),
            null,
            null,
            null,
            null,
            "created_at ASC",
            limit.toString(),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val uris = cursor.getString(4)?.lines()?.filter(String::isNotBlank) ?: emptyList()
                pending += LocalClipboard(
                    payload = mapOf(
                        "content_hash" to cursor.getString(0),
                        "content_type" to cursor.getString(1),
                        "value" to (cursor.getString(2) ?: ""),
                        "filename" to cursor.getString(3),
                        "uris" to uris,
                    ),
                    binaryData = if (cursor.isNull(5)) null else cursor.getBlob(5),
                )
            }
        }
        return pending
    }

    fun completeUpload(hash: String) {
        writableDatabase.delete("pending_uploads", "content_hash = ?", arrayOf(hash))
    }
}
